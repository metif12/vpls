module hir

import intern { Pool }
import modules.task { Control }
import modules.lexer { Identifier }
import modules.ast { Binding, Initializer }
import modules.syntax { Element, Kind, Walk }

type BodyStep = BodyFrame | LocalDeclaration

type FieldOwner = ValueOrigin | ArgumentSlot

type FrameRole = MatchPatterns | ReferenceKind | FieldOwner

struct LocalOrigin {
	selection Span
	signature Span
	mutable   bool
}

struct LocalDeclaration {
	scope ScopeId
	names ast.Bindings
	kind  LocalKind
	typ   ?ValueOrigin
}

struct BodyFrame {
	scope ScopeId
	role  FrameRole = ReferenceKind.value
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

pub struct BodyBuffer {
	check_types bool
pub mut:
	checks []TypeCheck
mut:
	control     Control
	names       Pool
	frames      []BodyStep
	value_steps []ValueStep
}

pub fn BodyBuffer.checking(control Control) BodyBuffer {
	return BodyBuffer{ check_types: true, control: control }
}

fn (mut w BodyBuffer) reverse_frames(first int) {
	mut left, mut right := first, w.frames.len - 1
	for left < right {
		w.frames[left], w.frames[right] = w.frames[right], w.frames[left]
		left++
		right--
	}
}

struct BodyLowering {
	BodyDetails
mut:
	work      &BodyBuffer
	functions SparseMap[int, Element]
}

fn (mut l BodyLowering) declarations(node Element,
	kind LocalKind, scope ScopeId, typ ?ValueOrigin) {
	start := l.locals.len
	signature := SignatureSpan.read(node).Span
	mutable := node.after(.kw_mut) != none
	names := ast.Children.new[ast.Name](node)
	for name in names {
		span := Span{name.start, name.end}
		origin := LocalOrigin{span, signature, mutable}
		l.declare(name.borrowed_text(), origin, kind, scope)
	}
	if origin := typ {
		l.local_types(start, l.locals.len, origin)
	}
}

fn (mut l BodyLowering) declare(name string, origin LocalOrigin,
	kind LocalKind, scope ScopeId) {
	key := Identifier.unescape(name)
	if key == '_' || key.len == 0 {
		return
	}
	id := LocalId{l.locals.len}
	name_id := l.work.names.intern(key)
	l.locals << Local{name_id, scope, l.references.len, kind, origin.mutable}
	l.local_sites.append(id, origin.selection)
	if origin.signature != origin.selection {
		l.signatures.append(id, origin.signature)
	}
}

fn (mut l BodyLowering) finish(binding LocalDeclaration) {
	mut start := l.locals.len
	for name in binding.names {
		if binding.kind == .iterator { start = l.locals.len }
		l.binding(name, binding.kind, binding.scope)
	}
	if start == l.locals.len { return }
	mut typ := binding.typ or { return }
	if binding.kind == .iterator { typ = l.project(typ, .iteration) }
	l.local_types(start, l.locals.len, typ)
}

fn (mut l BodyLowering) local_types(start int, end int, typ ValueOrigin) {
	if start < end { l.require_value(typ) }
	for index in start .. end {
		l.types.append(LocalId{index}, typ)
	}
}

fn (mut l BodyLowering) bindings(names ast.Bindings,
	kind LocalKind, scope ScopeId) {
	for binding in names {
		l.binding(binding, kind, scope)
	}
}

fn (mut l BodyLowering) binding(binding Binding,
	kind LocalKind, scope ScopeId) {
	token := binding.token
	span := Span{token.start, token.end}
	origin := LocalOrigin{span, span, binding.mutable}
	name := token.borrowed_text()
	l.declare(name, origin, kind, scope)
}

fn (mut l BodyLowering) visit(node Element, frame BodyFrame) {
	input := frame.role
	if input is MatchPatterns {
		l.match_arm(node, frame.scope, input.subject)
		return
	}
	if input is FieldOwner {
		l.field(node, frame.scope, input)
		return
	}
	role := input as ReferenceKind
	rule := body_rules[int(node.kind)]
	if rule is ScopedRule {
		action := rule as ScopedRule
		action(mut l, node, frame.scope)
		return
	}
	action := rule as BodyTraversal
	match action {
		.ignore {}
		.children { l.children(node, frame.scope, role) }
		.value { l.value(node, frame.scope, role: role, needed: false) }
		.type_name { l.reference(node, frame.scope, .type_name) }
	}
}

fn (mut l BodyLowering) children(node Element, scope ScopeId,
	role ReferenceKind) {
	frame := BodyFrame{ scope: scope, role: role, walk: node.children() }
	l.work.frames << frame
}

fn (mut l BodyLowering) scoped(node Element, parent ScopeId) {
	l.children(node, l.scope(parent, .inherit), .value)
}

fn (mut l BodyLowering) run(region Element) bool {
	l.work.frames << BodyFrame.region(region, root_scope)
	mut steps := 0
	for l.work.frames.len > 0 {
		if l.work.control.checkpoint(steps) { return false }
		steps++
		last := l.work.frames.len - 1
		mut step := &l.work.frames[last]
		if mut step is LocalDeclaration {
			l.finish(step)
			l.work.frames.delete_last()
			continue
		}
		mut frame := &(step as BodyFrame)
		node := frame.walk.node() or {
			l.work.frames.delete_last()
			continue
		}
		l.visit(node, *frame)
	}
	return !l.work.control.checkpoint(0)
}

fn (mut l BodyLowering) statement(node Element, scope ScopeId) {
	list := node.lookup(.expression_list) or { node }
	value := list.children().only_node() or { list }
	bare := value.kind == .member_expression
	role := if bare { ReferenceKind.discarded } else { .value }
	l.children(list, scope, role)
}

fn (mut l BodyLowering) assignment(node Element, scope ScopeId) {
	mut children := node.children()
	left := children.node() or { return }
	write := BodyFrame{scope, ReferenceKind.write, Walk.single(left)}
	right := children.only_node() or {
		l.work.frames << write
		return
	}
	check := l.work.check_types && node.after(.assign) != none
	if !check && ast.Selector.implicit(right) == none {
		l.work.frames << BodyFrame{ scope: scope, walk: children }
		l.work.frames << write
		return
	}
	origin := l.value(left, scope, role: .write) or {
		l.work.frames << BodyFrame.region(right, scope)
		return
	}
	l.expected_value(right, scope, origin)
}

fn (mut l BodyLowering) argument(node Element, scope ScopeId) {
	mutable := node.after(.kw_mut) != none
	role := if mutable { ReferenceKind.write } else { .value }
	l.children(node, scope, role)
}

fn (mut l BodyLowering) initializer(node Element, scope ScopeId) {
	initializer := Initializer.cast(node) or { return }
	kind := match node.kind {
		.iterator_clause { LocalKind.iterator }
		else { LocalKind.variable }
	}
	slot := l.work.frames.len
	binding := LocalDeclaration{scope, initializer.names, kind, none}
	l.work.frames << binding
	value := match kind {
		.iterator { initializer.values.only_node() }
		else { initializer.value() }
	}
	expression := value or {
		l.work.frames << BodyFrame{ scope: scope, walk: initializer.values }
		return
	}
	origin := l.value(expression, scope)
	l.work.frames[slot] = LocalDeclaration{ ...binding, typ: origin }
}

const value_expressions = [
	Kind.name,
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
	.map_expression,
	.slice_expression,
	.string_expression,
	.interpolation,
	.array_literal,
	.construction_body,
	.field_initializer,
	.map_entry,
	.update_expression,
	.launch_expression,
	.send_expression,
]!

enum BodyTraversal as u8 {
	ignore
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
	rules[int(Kind.expression_statement)] = ScopedRule(BodyLowering.statement)
	rules[int(Kind.named_type)] = BodyTraversal.type_name
	rules[int(Kind.qualified_type)] = BodyTraversal.type_name
	rules[int(Kind.comptime_for)] = ScopedRule(BodyLowering.reflection_loop)
	rules[int(Kind.comptime_if)] = ScopedRule(BodyLowering.conditional_regions)
	rules[int(Kind.comptime_block)] = ScopedRule(BodyLowering.scoped)
	rules[int(Kind.block)] = ScopedRule(BodyLowering.scoped)
	rules[int(Kind.for_statement)] = ScopedRule(BodyLowering.scoped)
	rules[int(Kind.match_expression)] = ScopedRule(BodyLowering.match_subject)
	rules[int(Kind.return_statement)] = ScopedRule(BodyLowering.return_value)
	rules[int(Kind.binary_expression)] = ScopedRule(BodyLowering.binary)
	rules[int(Kind.sql_statement)] = ScopedRule(BodyLowering.sql_region)
	rules[int(Kind.sql_clause)] = ScopedRule(BodyLowering.sql_region)
	rules[int(Kind.select_branch)] = ScopedRule(BodyLowering.select_arm)
	rules[int(Kind.asm_constraint)] = ScopedRule(BodyLowering.assembly_operand)
	rules[int(Kind.struct_type)] = ScopedRule(BodyLowering.aggregate)
	rules[int(Kind.union_type)] = ScopedRule(BodyLowering.aggregate)
	rules[int(Kind.array_initializer)] = ScopedRule(BodyLowering.array)
	rules[int(Kind.builtin_expression)] = ScopedRule(BodyLowering.builtin)
	rules[int(Kind.assignment_statement)] = ScopedRule(BodyLowering.assignment)
	rules[int(Kind.argument)] = ScopedRule(BodyLowering.argument)
	rules[int(Kind.local_declaration)] = ScopedRule(BodyLowering.initializer)
	rules[int(Kind.iterator_clause)] = ScopedRule(BodyLowering.initializer)
	rules[int(Kind.if_expression)] = ScopedRule(BodyLowering.branch)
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
