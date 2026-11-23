module hir

import modules.ast { Children, NamePath, NominalHead, Selector }
import modules.syntax { Element, Walk }
import modules.lexer { Identifier }

pub enum ValueUse as u8 {
	invalid
	payload
	construct
	typed
	call
	application
	specialize
	address
	dereference
	index
	option
	result
	unwrap
	checked_index
}

fn ValueUse.from(node Element) ?ValueUse {
	operator := match node.kind {
		.call_expression { return ValueUse.call }
		.bracket_application { return ValueUse.application }
		.index_expression { return ValueUse.index }
		.prefix_expression, .postfix_expression {
			mut children := node.children()
			children.token()?.token
		}
		else { return none }
	}
	use := match operator {
		.ampersand { ValueUse.address }
		.star { ValueUse.dereference }
		.question { ValueUse.option }
		.bang { ValueUse.result }
		else { return none }
	}
	prefix := use in [.address, .dereference]
	if prefix != (node.kind == .prefix_expression) {
		return none
	}
	return use
}

const application_uses = [ValueUse.application, .specialize]!

fn (use ValueUse) indexed(arguments Walk) ?ValueUse {
	mut children := arguments
	argument := children.node()?
	single := children.node() == none
	indexable := single && ast.TypeRef.cast(argument) == none
	if indexable {
		return use
	}
	return if use == .application { ValueUse.specialize } else { none }
}

fn ValueUse.call_arguments(callee Element, arguments Walk) bool {
	member := Selector.cast(callee) or { return true }
	if member.receiver == none { return true }
	token := member.name() or { return true }
	name := token.borrowed_text()
	implicit := Identifier.unescape(name) in ['map', 'filter', 'any', 'all']
	if !implicit {
		return true
	}
	mut children := arguments
	mut argument := children.node() or { return false }
	for argument.kind in [.group_expression, .argument] {
		mut inner := argument.children()
		argument = inner.node() or { return false }
	}
	return match argument.kind {
		.function_expression, .lambda_expression { true }
		else { false }
	}
}

@[noinit]
pub struct ValueOrigin {
	start int
	end   int
pub:
	reference ReferenceId @[required]
}

pub fn (o ValueOrigin) plain() bool {
	return o.start == o.end
}

fn (mut l BodyLowering) project(origin ValueOrigin,
	use ValueUse) ValueOrigin {
	last := origin.end - 1
	previous := l.projections[last] or { ValueUse.invalid }
	indexed := !origin.plain() && previous in [.index, .application]
	indexed_use := match use {
		.option { ValueUse.invalid }
		.result, .unwrap { ValueUse.checked_index }
		else { use }
	}
	if indexed && indexed_use != use {
		l.projections[last] = indexed_use
		return origin
	}
	start := if origin.plain() { l.projections.len } else { origin.start }
	l.projections << use
	return ValueOrigin{start, l.projections.len, origin.reference}
}

pub struct FunctionResult {}

pub struct MatchedValue {
pub:
	origin ValueOrigin
}

pub struct ArgumentSlot {
pub:
	callee ValueOrigin
	index  int
}

pub type ExpectedType = ArgumentSlot | FunctionResult | MatchedValue | ValueOrigin

pub enum ArgumentKind as u8 {
	unknown
	contextual
}

pub type ArgumentSource = &TypeHint | string | ArgumentKind

fn (mut l BodyLowering) call_argument(node Element, scope ScopeId,
	slot ArgumentSlot) ArgumentSource {
	if token := Selector.implicit(node) {
		l.implicit(token, scope, slot)
		return ArgumentKind.contextual
	}
	unknown := ArgumentSource(ArgumentKind.unknown)
	if !slot.callee.plain() { return unknown }
	if node.kind == .name {
		mut parts := node.children()
		word := parts.token() or { return unknown }
		return l.work.names.intern(Identifier.unescape(word.borrowed_text()))
	}
	if node.kind != .struct_expression { return unknown }
	mut children := node.children()
	name := children.node() or { return unknown }
	typ := ShapedType.argument(name) or { return unknown }
	hint := TypeHint.from(typ) or { return unknown }
	return &hint
}

fn (mut l BodyLowering) implicit(token Element, scope ScopeId,
	expected ExpectedType) {
	match expected {
		ValueOrigin { l.require_value(expected) }
		MatchedValue { l.require_value(expected.origin) }
		ArgumentSlot { l.require_value(expected.callee) }
		FunctionResult {}
	}
	id := l.path_part(token, scope, .implicit_member, none)
	l.expectations.append(id, expected)
}

fn (mut l BodyLowering) call_inputs(walk Walk, callee ValueOrigin, needed bool) {
	mut args := ast.PositionalArguments.from(walk)
	if (!needed || !callee.plain()) && !args.contextual() { return }
	scope := l.references[callee.reference.index].scope
	first := l.evidence.len
	mut known := false
	for {
		arg := args.next() or { break }
		slot := ArgumentSlot{callee, arg.slot}
		source := l.call_argument(arg.value, scope, slot)
		if !callee.plain() { continue }
		if source is ArgumentKind && source == .unknown { continue }
		end := first + arg.slot
		for l.evidence.len < end { l.evidence << ArgumentKind.unknown }
		l.evidence << source
		known = known || source !is ArgumentKind
	}
	if known {
		l.actuals.append(callee.reference, Span{first, l.evidence.len})
	} else {
		l.evidence.trim(first)
	}
}

struct MemberStep {
	site Element
	role ReferenceKind
}

struct Projection {
	arguments Walk
	use       ValueUse
}

type ValueStep = MemberStep | Projection

@[params]
struct ValueRequest {
	role   ReferenceKind
	needed bool = true
}

fn (mut l BodyLowering) value(node Element, scope ScopeId, request ValueRequest) ?ValueOrigin {
	access := request.role
	role := if access == .write { ReferenceKind.value } else { access }
	mut current := node
	mut member_role := role
	l.work.value_steps.clear()
	for {
		next := l.value_operand(current, scope, member_role) or { break }
		current = next
		if role != .value { continue }
		step := l.work.value_steps[l.work.value_steps.len - 1] or { continue }
		if step is Projection && step.use in application_uses { continue }
		callee := step is Projection && step.use == .call
		member_role = if callee { .callee } else { .value }
	}
	mut origin := l.value_root(current, scope, role)?
	for index := l.work.value_steps.len - 1; index >= 0; index-- {
		step := l.work.value_steps[index]
		needed := request.needed || index > 0
		origin = l.value_step(step, origin, needed)
	}
	if access == .write && origin.plain() {
		slot := origin.reference.index
		l.references[slot] = Reference{ ...l.references[slot], kind: .write }
	}
	return origin
}

fn (mut l BodyLowering) value_step(step ValueStep, origin ValueOrigin,
	needed bool) ValueOrigin {
	if step is MemberStep {
		scope := l.references[origin.reference.index].scope
		id := l.path_part(step.site, scope, step.role, origin)
		return ValueOrigin{ reference: id }
	}
	projection := step as Projection
	use := projection.use
	if use == .call { l.call_inputs(projection.arguments, origin, needed) }
	if origin.plain() && use in application_uses {
		l.specialize(origin.reference, projection.arguments)
	}
	return l.project(origin, use)
}

fn (mut l BodyLowering) value_operand(node Element,
	scope ScopeId, role ReferenceKind) ?Element {
	if member := Selector.cast(node) {
		receiver := member.receiver?
		l.work.value_steps << MemberStep{member.site, role}
		return receiver
	}
	if node.kind in [.group_expression, .expression_list] {
		return node.children().only_node()
	}
	if node.kind == .or_expression {
		operand := l.handler(node, scope)?
		l.work.value_steps << Projection{node.children(), .unwrap}
		return operand
	}
	mut use := ValueUse.from(node)?
	mut children := node.children()
	operand := children.node()?
	if use in [.index, .application] {
		use = use.indexed(children)?
	}
	visit_arguments := match use {
		.application, .specialize, .index { true }
		.call { ValueUse.call_arguments(operand, children) }
		else { false }
	}
	if visit_arguments {
		frame := BodyFrame{ scope: scope, walk: children }
		l.work.frames << frame
	}
	l.work.value_steps << Projection{children, use}
	return operand
}

fn (mut l BodyLowering) value_root(node Element, scope ScopeId,
	role ReferenceKind) ?ValueOrigin {
	named := match node.kind {
		.struct_expression { return l.construction(node, scope) }
		.array_initializer, .map_expression { return l.container(node, scope) }
		.name, .named_type, .qualified_type { true }
		else { false }
	}
	if named {
		path := NamePath.cast(node)?
		reference := l.path(path, scope, role)
		return ValueOrigin{ reference: reference }
	}
	if node.kind == .postfix_expression {
		l.children(node, scope, .write)
		return none
	}
	frame := if node.kind in value_expressions {
		BodyFrame{scope, role, node.children()}
	} else {
		BodyFrame.region(node, scope)
	}
	l.work.frames << frame
	return none
}

fn (mut l BodyLowering) container(node Element,
	scope ScopeId) ?ValueOrigin {
	mut outer := TypeLayer.nominal
	if node.kind == .array_initializer {
		l.array(node, scope)
		mut children := node.children()
		children.token()?
		fixed := children.next()?.token != .right_bracket
		outer = if fixed { .fixed_array } else { .array }
	} else {
		l.children(node, scope, .value)
	}
	inner := Children.new[ast.TypeRef](node).first()?
	typ := ShapedType.lower(inner, outer)?
	return l.type_value(typ, scope)
}

fn (mut l BodyLowering) construction(node Element,
	scope ScopeId) ?ValueOrigin {
	mut walk := node.children()
	name := walk.node()?
	values := BodyFrame{ scope: scope, walk: walk }
	l.work.frames << values
	head := NominalHead.cast(name) or {
		typ := BodyFrame{scope, ReferenceKind.type_name, Walk.single(name)}
		l.work.frames << typ
		return none
	}
	receiver := l.nominal(head, scope)
	if fields := node.lookup(.construction_body) {
		l.field_labels(fields, receiver, scope)
	}
	return l.project(ValueOrigin{ reference: receiver }, .construct)
}

fn (mut l BodyLowering) field_labels(node Element,
	receiver ReferenceId, scope ScopeId) {
	origin := ValueOrigin{ reference: receiver }
	for field in node.children() {
		if field.kind != .field_initializer { continue }
		mut values := field.children()
		name := values.token() or { continue }
		if !name.token.is_word() { continue }
		colon := values.token() or { continue }
		if colon.token != .colon { continue }
		id := l.path_part(name, scope, .field, origin)
		expr := values.only_node() or { continue }
		token := Selector.implicit(expr) or { continue }
		field_type := ValueOrigin{ reference: id }
		l.implicit(token, scope, field_type)
	}
}

fn (mut l BodyLowering) array(node Element, scope ScopeId) {
	start := l.work.frames.len
	frame := BodyFrame{
		scope: scope
		walk:  node.prefix(.construction_body)
	}
	l.work.frames << frame
	fields := node.lookup(.construction_body) or { return }
	for entry in fields.children() {
		l.array_entry(entry, scope)
	}
	l.work.reverse_frames(start)
}

fn (mut l BodyLowering) array_entry(node Element, parent ScopeId) {
	if node.kind != .field_initializer { return }
	mut values := node.children()
	label := values.token() or { return }
	element := label.matches('init')
	if !element && !label.matches('len') && !label.matches('cap') { return }
	colon := values.token() or { return }
	if colon.token != .colon { return }
	scope := if element { l.scope(parent, .inherit) } else { parent }
	if element {
		l.locals << Local{'index', scope, l.references.len, .implicit, false}
	}
	frame := BodyFrame{ scope: scope, walk: values }
	l.work.frames << frame
}
