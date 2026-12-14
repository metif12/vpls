module hir

import modules.task { Control }
import modules.lexer { Identifier }
import modules.ast { Binding, Assignment, Function }
import modules.syntax { Element, Walk }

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

struct AssignedValues {
	values Walk
	scope  ScopeId
	first  int
	check  bool
	width  int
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
		.root, .block { node.children() }
		else { Walk.single(node) }
	}
	return BodyFrame{ scope: scope, walk: walk }
}

const initializers = [
	syntax.Kind.const_declaration,
	.global_binding,
	.field_declaration,
	.embedded_type,
]!

pub struct BodyLowering {
	BodyDetails
	check_types bool
pub:
	control Control
pub mut:
	checks []TypeCheck
mut:
	guards          []OptionGuard
	writes          map[int]AssignmentValue
	argument_sites  []NameSite[ScopeId]
	local_spans     []NameSite[LocalId]
	reference_spans []NameSite[ReferenceId]
	names           NamePool
	required        InputSet
	functions       []NestedFunction
	frames          []BodyStep
	value_steps     []ValueStep
	calls           []CallInputs
	binding_values  []ValueInput
}

pub fn BodyLowering.checking(control Control) BodyLowering {
	return BodyLowering{ check_types: true, control: control }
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
	l.local_spans << NameSite[LocalId]{id, origin.selection}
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
	if Operand.handles(node.kind) {
		l.value(node, scope, role: role)
		return
	}
	match node.kind {
		.if_expression { l.conditional(node, scope, none) }
		.named_type, .qualified_type { l.reference(node, scope, .type_name) }
		.expression_statement { l.statement(node, scope) }
		.comptime_for { l.reflection_loop(node, scope) }
		.comptime_if { l.conditional_regions(node, scope) }
		.comptime_block, .block, .for_statement {
			l.children(node, l.scope(scope), .value)
		}
		.match_expression, .binary_expression { l.match_subject(node, scope) }
		.return_statement { l.return_value(node, scope) }
		.sql_statement, .sql_clause { l.sql_region(node, scope) }
		.select_branch { l.select_arm(node, scope) }
		.asm_constraint { l.assembly_operand(node, scope) }
		.builtin_expression { l.builtin(node, scope) }
		.assignment_statement { l.assignment(node, scope) }
		.argument { l.argument(node, scope) }
		.local_declaration, .guard_expression, .iterator_clause {
			l.initializer(node, scope)
		}
		.lambda_expression { l.lambda(node, scope) }
		.struct_type, .union_type, .struct_declaration, .union_declaration,
		.enum_declaration, .type_declaration, .sum_declaration,
		.interface_declaration {
			l.type_scope(node, scope)
		}
		.sql_expression, .sql_body, .comptime_member,
		.select_expression, .select_body, .lock_expression,
		.lock_clause, .asm_expression, .asm_inputs, .asm_outputs,
		.member_list, .member_section, .field_declaration,
		.enum_variant, .embedded_type, .implements_clause, .parameter,
		.parameter_list, .declaration_parameters, .type_argument,
		.type_expression, .channel_expression, .defer_statement,
		.assert_statement, .unsafe_expression, .labeled_statement,
		.condition_clause, .for_clause, .range_expression, .guard_binding,
		.cast_expression, .type_test_expression, .match_body,
		.match_pattern, .match_patterns, .expression_list,
		.update_expression, .string_expression,
		.interpolation, .construction_body, .field_initializer,
		.map_entry, .launch_expression, .send_expression {
			l.children(node, scope, role)
		}
		else {
			if ast.TypeRef.cast(node) != none { l.children(node, scope, role) }
		}
	}
}

fn (mut l BodyLowering) children(node Element, scope ScopeId,
	role ReferenceKind) {
	frame := BodyFrame{ scope: scope, action: role, walk: node.children() }
	l.frames << frame
}

fn (mut l BodyLowering) order_frames(start int) {
	last := l.frames.len - 1
	for i in 0 .. (l.frames.len - start) / 2 {
		a, b := start + i, last - i
		l.frames[a], l.frames[b] = l.frames[b], l.frames[a]
	}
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
		Patterns, ElementContext { action.visit(node, scope, mut l) }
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

fn (mut l BodyLowering) assignment(node Element, scope ScopeId) {
	stmt := Assignment.cast(node) or { return }
	check := stmt.mode == .parallel
	layout := stmt.layout(l.control) or {
		reads := BodyFrame{ scope: scope, walk: stmt.values }
		targets := stmt.targets.Walk
		writes := BodyFrame{ReferenceKind.write, scope, targets}
		l.frames << reads
		l.frames << writes
		return
	}
	first := l.binding_values.len
	group := AssignedValues{stmt.values, scope, first, check, layout.width}
	l.frames << group
	l.read_values(stmt.targets.Walk, scope, role: .write)
}

fn (mut l BodyLowering) assign_values(group AssignedValues) {
	scope := group.scope
	mut values := group.values
	if group.width > 1 {
		value := values.node() or { return }
		slots := Span{group.first, l.binding_values.len}
		range := Span.trimmed(value)
		l.value(value, scope, sink: ResultBindings{slots, range})
		return
	}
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
			origin = l.scopes[scope.index].parent
			LocalKind.guard
		}
		.iterator_clause { .iterator }
		else { .variable }
	}
	group := LocalBindings{scope, kind, stmt.targets, l.binding_values.len}
	l.frames << group
	layout := stmt.layout(l.control) or {
		l.frames << BodyFrame{ scope: origin, walk: stmt.values }
		return
	}
	for _ in 0 .. layout.offset {
		l.binding_values << InputKind.unknown
	}
	use := match kind {
		.iterator { ValueUse.iteration }
		.guard { ValueUse.unwrap }
		else { ValueUse.identity }
	}
	if layout.width > 1 {
		value := stmt.values.only_node() or { return }
		slots := Span{group.first, group.first + layout.width}
		results := ResultBindings{ slots: slots }
		l.value(value, origin, sink: results, use: use)
		return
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
		slot := BindingSlot(l.binding_values.len)
		l.binding_values << InputKind.unknown
		l.value(value, scope, ValueRequest{ ...mode, sink: slot })
	}
}

pub fn (mut l BodyLowering) region(index &Index, root Element,
	previous map[int]&Body) !Region {
	mut builder := RegionBuilder{ work: &l, previous: previous }
	span := Span{root.start, root.end}
	id := index.walk(root, l.control, mut builder, span)!
	return Region{id, index, builder.fragments, builder.bodies}
}

fn (mut l BodyLowering) reset(region Element) {
	mut names, mut inputs := 0, 0
	mut walk := region.walk()
	for step := 0; ; step++ {
		if l.control.checkpoint(step) { break }
		part := walk.next() or { break }
		names += int(part.token == .identifier)
		if part.kind != .call_expression { continue }
		arity := part.children().count_nodes() - 1
		inputs += int_max(0, arity)
	}
	root := LexicalScope{ parent: root_scope, boundary: root_scope }
	l.local_spans = []NameSite[LocalId]{}
	l.reference_spans = []NameSite[ReferenceId]{cap: names}
	l.BodyDetails = BodyDetails{
		scopes:     [root]
		references: []Reference{cap: names}
		evidence:   []ValueInput{cap: inputs}
	}
	l.argument_sites.clear()
	l.required.clear()
	l.functions.clear()
	l.frames.clear()
	l.value_steps.clear()
	l.calls.clear()
	l.binding_values.clear()
	l.checks.clear()
	l.guards.clear()
	l.writes.clear()
}

pub fn (mut l BodyLowering) body(node Element, owner ItemId) ?&Body {
	function := Function.cast(node)
	region := if function != none {
		node.lookup(.block)?
	} else if node.kind == .root {
		node
	} else if node.kind == .enum_declaration {
		node.lookup(.member_list)?
	} else {
		if node.kind !in initializers { return none }
		mut values := node.after(.assign)?
		values.node()?
	}
	l.reset(region)
	if callable := function {
		l.parameters(node, root_scope)
		l.arguments(callable, root_scope, root_scope)
	}
	if !l.run(region) { return none }
	return l.build(owner, Span{region.start, region.end})
}

fn (mut l BodyLowering) build(owner ItemId, range Span) &Body {
	l.scopes.index_subtrees()
	references := SiteRanges.indexed(mut l.reference_spans)
	NameSite.order(mut l.argument_sites)
	mut calls := []ReferenceId{cap: l.argument_sites.len}
	for site in l.argument_sites {
		call := references.at(site.selection.start) or { continue }
		l.scopes[site.id.index].argument = calls.len
		calls << call.id
	}
	mut body := Body{
		shorthand:       calls
		BodyDetails:     l.BodyDetails
		local_sites:     SiteRanges.indexed(mut l.local_spans)
		reference_sites: references
		owner:           owner
		range:           range
		names:           LocalNames.from(l.locals)
	}
	body.bind_captures()
	for guard in l.guards { l.apply(guard, mut body) }
	body = Body{ ...body, inputs: l.required.resolve(&l.BodyDetails) }
	return &body
}
