module hir

import modules.task { Control }
import modules.lexer { Identifier }
import modules.ast { Binding, Assignment }
import modules.syntax { Element, Kind, Walk }

type BodyStep = BodyFrame | LocalBindings | &BranchResult | AssignedValues

struct LocalOrigin {
	selection Span
	signature Span
	mutable   bool
}

struct LocalBindings {
	scope ScopeId
	kind  LocalKind
	names ast.Bindings
	first int
}

type FrameAction = ReferenceKind
	| ReferenceUse
	| Patterns
	| &BranchResult
	| ElementContext

struct BodyFrame {
	action FrameAction = ReferenceKind.value
	scope  ScopeId
mut:
	walk Walk
}

fn BodyFrame.region(node Element, scope ScopeId) BodyFrame {
	walk := match node.kind {
		.block { node.children() }
		else { Walk.single(node) }
	}
	return BodyFrame{ scope: scope, walk: walk }
}

pub struct BodyLowering {
	BodyDetails
	check_types bool
pub mut:
	checks []TypeCheck
mut:
	control         Control
	names           NamePool
	required        InputSet
	functions       []NestedFunction
	frames          []BodyStep
	value_steps     []ValueStep
	binding_values  []ValueInput
	locals          []Local
	references      []Reference
	local_sites     []NameSite[LocalId]
	reference_sites []NameSite[ReferenceId]
}

pub fn BodyLowering.checking(control Control) BodyLowering {
	return BodyLowering{ check_types: true, control: control }
}

fn BodyLowering.snapshot[T](rows []T) []T {
	mut owned := []T{cap: rows.len}
	owned << rows
	return owned
}

fn (mut w BodyLowering) reverse_frames(first int) {
	mut left, mut right := first, w.frames.len - 1
	for left < right {
		w.frames[left], w.frames[right] = w.frames[right], w.frames[left]
		left++
		right--
	}
}

fn (mut l BodyLowering) declarations(node Element,
	kind LocalKind, scope ScopeId, typ ?ValueOrigin) {
	signature := SignatureSpan.read(node).Span
	mutable := node.after(.kw_mut) != none
	names := ast.Children.new[ast.Name](node)
	for name in names {
		span := Span{name.start, name.last.end}
		origin := LocalOrigin{span, signature, mutable}
		word := name.borrowed_text()
		id := l.declare(word, origin, kind, scope) or { continue }
		if typ != none { l.local_type(id, typ) }
	}
}

fn (mut l BodyLowering) declare(name string, origin LocalOrigin,
	kind LocalKind, scope ScopeId) ?LocalId {
	key := Identifier.unescape(name)
	if key == '_' || key.len == 0 { return none }
	id := LocalId{l.locals.len}
	label := l.names.intern(key).name
	local := Local{label, scope, l.references.len, kind, origin.mutable}
	l.locals << local
	l.local_sites << NameSite[LocalId]{id, origin.selection}
	if origin.signature != origin.selection {
		l.signatures.append(id, origin.signature)
	}
	return id
}

fn (mut l BodyLowering) finish(group LocalBindings) {
	mut names := group.names
	for slot := group.first; ; slot++ {
		name := names.next() or { break }
		id := l.binding(name, group.kind, group.scope) or { continue }
		typ := l.binding_values[slot] or { continue }
		if typ is ValueOrigin { l.local_type(id, typ) }
	}
	l.binding_values.trim(group.first)
}

fn (mut l BodyLowering) local_type(id LocalId, typ ValueOrigin) {
	l.required.include(typ.root)
	l.types.append(id, typ)
}

fn (mut l BodyLowering) binding(binding Binding,
	kind LocalKind, scope ScopeId) ?LocalId {
	token := binding.token
	span := Span{token.start, token.end}
	origin := LocalOrigin{span, span, binding.mutable}
	name := token.borrowed_text()
	return l.declare(name, origin, kind, scope)
}

fn (mut l BodyLowering) visit(node Element, scope ScopeId,
	role ReferenceKind) {
	rule := body_rules[int(node.kind)]
	if rule is ScopedRule {
		action := rule as ScopedRule
		action(mut l, node, scope)
		return
	}
	action := rule as BodyTraversal
	match action {
		.conditional { l.conditional(node, scope, none) }
		.ignore {}
		.children { l.children(node, scope, role) }
		.value { l.value(node, scope, role: role) }
		.type_name { l.reference(node, scope, .type_name) }
	}
}

fn (mut l BodyLowering) children(node Element, scope ScopeId,
	role ReferenceKind) {
	frame := BodyFrame{ scope: scope, action: role, walk: node.children() }
	l.frames << frame
}

fn (mut l BodyLowering) scoped(node Element, parent ScopeId) {
	l.children(node, l.scope(parent), .value)
}

fn (mut l BodyLowering) run(region Element) bool {
	l.frames << BodyFrame.region(region, root_scope)
	mut steps := 0
	for l.frames.len > 0 {
		if l.control.checkpoint(steps) { return false }
		steps++
		last := l.frames.len - 1
		mut step := &l.frames[last]
		if mut step is BodyFrame {
			l.traverse(mut step)
			continue
		}
		mut action := l.frames.pop()
		if mut action is &BranchResult {
			value := action.finish(mut l) or { return false }
			l.resume(action.run, value)
			continue
		}
		match action {
			LocalBindings { l.finish(action) }
			AssignedValues { l.assign_values(action) }
			else {}
		}
	}
	return !l.control.checkpoint(0)
}

fn (mut l BodyLowering) traverse(mut frame BodyFrame) {
	mut action := frame.action
	scope := frame.scope
	node := frame.walk.node() or {
		if mut action is &BranchResult { action.record(InputKind.unknown, l) }
		l.frames.delete_last()
		return
	}
	if mut action is &BranchResult {
		mut rest := frame.walk
		if rest.node() != none {
			l.visit(node, scope, .value)
			return
		}
		l.frames.delete_last()
		action.yield_value(node, scope, mut l)
		return
	}
	match action {
		ReferenceKind { l.visit(node, scope, action) }
		ReferenceUse { l.field(node, scope, action) }
		Patterns { l.pattern(node, scope, action) }
		ElementContext { action.visit(node, scope, mut l) }
		else {}
	}
}

fn (mut l BodyLowering) statement(node Element, scope ScopeId) {
	list := node.lookup(.expression_list) or { node }
	value := list.children().only_node() or { list }
	bare := value.kind == .member_expression
	role := if bare { ReferenceKind.discarded } else { .value }
	l.children(list, scope, role)
}

struct AssignedValues {
	values Walk
	scope  ScopeId
	first  int
	check  bool
}

fn (mut l BodyLowering) assignment(node Element, scope ScopeId) {
	stmt := Assignment.cast(node) or { return }
	check := stmt.mode == .parallel
	if stmt.value_offset(l.control) == none {
		reads := BodyFrame{ scope: scope, walk: stmt.values }
		targets := stmt.targets.Walk
		writes := BodyFrame{ReferenceKind.write, scope, targets}
		l.frames << reads
		l.frames << writes
		return
	}
	group := AssignedValues{stmt.values, scope, l.binding_values.len, check}
	l.frames << group
	l.read_values(stmt.targets.Walk, scope, role: .write)
}

fn (mut l BodyLowering) assign_values(group AssignedValues) {
	scope := group.scope
	mut values := group.values
	for slot in group.first .. l.binding_values.len {
		value := values.node() or { break }
		typ := l.binding_values[slot]
		needed := group.check || ast.Selector.implicit(value) != none
		if needed && typ is ValueOrigin {
			l.expected_value(value, scope, source: typ)
			continue
		}
		l.value(value, scope)
	}
	l.binding_values.trim(group.first)
}

fn (mut l BodyLowering) argument(node Element, scope ScopeId) {
	mutable := node.after(.kw_mut) != none
	role := if mutable { ReferenceKind.write } else { .value }
	l.children(node, scope, role)
}

fn (mut l BodyLowering) initializer(node Element, scope ScopeId) {
	stmt := Assignment.cast(node) or { return }
	mut origin := scope
	kind := match node.kind {
		.guard_expression {
			origin = l.scopes.environment(scope).parent
			LocalKind.guard
		}
		.iterator_clause { .iterator }
		else { .variable }
	}
	group := LocalBindings{scope, kind, stmt.targets, l.binding_values.len}
	l.frames << group
	offset := stmt.value_offset(l.control) or {
		l.frames << BodyFrame{ scope: origin, walk: stmt.values }
		return
	}
	for _ in 0 .. offset {
		l.binding_values << InputKind.unknown
	}
	use := match kind {
		.iterator { ValueUse.iteration }
		.guard { ValueUse.unwrap }
		else { ValueUse.identity }
	}
	l.read_values(stmt.values, origin, use: use)
}

fn (mut l BodyLowering) read_values(inputs Walk, scope ScopeId,
	mode ValueRequest) {
	mut values := inputs
	for {
		value := values.node() or { break }
		if atom := l.atom(value, scope, mode.role) {
			l.binding_values << l.project(atom, mode.use)
			continue
		}
		slot := BindingSlot{l.binding_values.len}
		l.binding_values << InputKind.unknown
		l.value(value, scope, ValueRequest{ ...mode, sink: slot })
	}
}

const value_expressions = [
	Kind.name,
	.array_initializer,
	.array_literal,
	.fixed_array_literal,
	.map_expression,
	.bracket_application,
	.or_expression,
	.call_expression,
	.struct_expression,
	.prefix_expression,
	.postfix_expression,
	.group_expression,
	.member_expression,
	.index_expression,
]!

const nested_body_kinds = [
	Kind.enum_variant,
	.comptime_member,
	.sql_expression,
	.sql_body,
	.select_expression,
	.select_body,
	.lock_expression,
	.lock_clause,
	.asm_expression,
	.asm_outputs,
	.asm_inputs,
	.member_list,
	.member_section,
	.field_declaration,
	.embedded_type,
	.generic_type,
	.reference_type,
	.option_type,
	.result_type,
	.modified_type,
	.variadic_type,
	.lifetime_type,
	.array_type,
	.fixed_array_type,
	.map_type,
	.channel_type,
	.thread_type,
	.parenthesized_type,
	.function_type,
	.sum_type,
	.parameter,
	.parameter_list,
	.declaration_parameters,
	.type_argument,
	.implements_clause,
	.type_expression,
	.channel_expression,
	.typeof_type,
	.defer_statement,
	.assert_statement,
	.unsafe_expression,
	.labeled_statement,
	.condition_clause,
	.for_clause,
	.range_expression,
	.cast_expression,
	.type_test_expression,
	.match_body,
	.match_pattern,
	.match_patterns,
	.expression_list,
	.slice_expression,
	.string_expression,
	.interpolation,
	.construction_body,
	.field_initializer,
	.map_entry,
	.update_expression,
	.launch_expression,
	.send_expression,
]!

enum BodyTraversal as u8 {
	ignore
	conditional
	children
	value
	type_name
}

type ScopedRule = fn (mut BodyLowering, Element, ScopeId)

type BodyRule = BodyTraversal | ScopedRule

const body_rules = BodyTraversal.rules()

fn BodyTraversal.rules() [256]BodyRule {
	ignore := BodyRule(BodyTraversal.ignore)
	mut rules := [256]BodyRule{init: ignore}
	for kind in value_expressions {
		rules[int(kind)] = BodyTraversal.value
	}
	for kind in nested_body_kinds {
		rules[int(kind)] = BodyTraversal.children
	}
	rules[int(Kind.if_expression)] = BodyTraversal.conditional
	rules[int(Kind.expression_statement)] = ScopedRule(BodyLowering.statement)
	rules[int(Kind.named_type)] = BodyTraversal.type_name
	rules[int(Kind.qualified_type)] = BodyTraversal.type_name
	rules[int(Kind.comptime_for)] = ScopedRule(BodyLowering.reflection_loop)
	rules[int(Kind.comptime_if)] = ScopedRule(BodyLowering.conditional_regions)
	rules[int(Kind.comptime_block)] = ScopedRule(BodyLowering.scoped)
	rules[int(Kind.block)] = ScopedRule(BodyLowering.scoped)
	rules[int(Kind.for_statement)] = ScopedRule(BodyLowering.scoped)
	matching := ScopedRule(BodyLowering.match_subject)
	rules[int(Kind.match_expression)] = matching
	rules[int(Kind.return_statement)] = ScopedRule(BodyLowering.return_value)
	rules[int(Kind.binary_expression)] = matching
	rules[int(Kind.sql_statement)] = ScopedRule(BodyLowering.sql_region)
	rules[int(Kind.sql_clause)] = ScopedRule(BodyLowering.sql_region)
	rules[int(Kind.select_branch)] = ScopedRule(BodyLowering.select_arm)
	rules[int(Kind.asm_constraint)] = ScopedRule(BodyLowering.assembly_operand)
	rules[int(Kind.struct_type)] = ScopedRule(BodyLowering.aggregate)
	rules[int(Kind.union_type)] = ScopedRule(BodyLowering.aggregate)
	rules[int(Kind.builtin_expression)] = ScopedRule(BodyLowering.builtin)
	rules[int(Kind.assignment_statement)] = ScopedRule(BodyLowering.assignment)
	rules[int(Kind.argument)] = ScopedRule(BodyLowering.argument)
	binding := ScopedRule(BodyLowering.initializer)
	rules[int(Kind.local_declaration)] = binding
	rules[int(Kind.guard_expression)] = binding
	rules[int(Kind.iterator_clause)] = binding
	rules[int(Kind.function_expression)] = ScopedRule(BodyLowering.closure)
	rules[int(Kind.lambda_expression)] = ScopedRule(BodyLowering.lambda)
	declaration := ScopedRule(BodyLowering.type_declaration)
	rules[int(Kind.struct_declaration)] = declaration
	rules[int(Kind.union_declaration)] = declaration
	rules[int(Kind.enum_declaration)] = declaration
	rules[int(Kind.type_declaration)] = declaration
	rules[int(Kind.sum_declaration)] = declaration
	rules[int(Kind.interface_declaration)] = declaration
	return rules
}
