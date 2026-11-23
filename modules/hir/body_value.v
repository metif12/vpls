module hir

import modules.ast { Children, MemberAccess, NamePath, NominalHead }
import modules.syntax { Element, Walk }
import modules.lexer { Identifier }

pub enum ValueUse as u8 {
	member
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

fn ValueUse.call_arguments(node Element) bool {
	callee := node.lookup(.member_expression) or { return true }
	member := MemberAccess.cast(callee) or { return true }
	token := member.name
	name := token.borrowed_text()
	implicit := Identifier.unescape(name) in ['map', 'filter', 'any', 'all']
	if !implicit {
		return true
	}
	mut children := node.children()
	children.node() or { return false }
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

struct ValueStep {
	syntax     Element
	projection ValueUse
	role       ReferenceKind
}

fn (mut l BodyLowering) value(node Element, scope ScopeId,
	access ReferenceKind) ?ValueOrigin {
	role := if access == .write { ReferenceKind.value } else { access }
	mut current := node
	mut member_role := role
	l.work.value_steps.clear()
	for {
		next := l.value_operand(current, scope, member_role) or { break }
		current = next
		if role != .value { continue }
		step := l.work.value_steps[l.work.value_steps.len - 1] or { continue }
		member_role = match step.projection {
			.call { .callee }
			.application, .specialize { member_role }
			else { .value }
		}
	}
	mut origin := l.value_root(current, scope, role)?
	for index := l.work.value_steps.len - 1; index >= 0; index-- {
		step := l.work.value_steps[index]
		if step.projection != .member {
			origin = l.project(origin, step.projection)
			continue
		}
		reference := l.path_part(step.syntax, scope, step.role, origin)
		origin = ValueOrigin{ reference: reference }
	}
	if access == .write && origin.plain() {
		slot := origin.reference.index
		l.references[slot] = Reference{ ...l.references[slot], kind: .write }
	}
	return origin
}

fn (mut l BodyLowering) value_operand(node Element,
	scope ScopeId, role ReferenceKind) ?Element {
	if member := MemberAccess.cast(node) {
		l.work.value_steps << ValueStep{member.name, .member, role}
		return member.receiver
	}
	if node.kind in [.group_expression, .expression_list] {
		return node.children().only_node()
	}
	if node.kind == .or_expression {
		operand := l.handler(node, scope)?
		l.work.value_steps << ValueStep{node, .unwrap, role}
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
		.call { ValueUse.call_arguments(node) }
		else { false }
	}
	if visit_arguments {
		frame := BodyFrame{ scope: scope, walk: children }
		l.work.frames << frame
	}
	l.work.value_steps << ValueStep{node, use, role}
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
		typ := BodyFrame{scope, .type_name, Walk.single(name)}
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
		l.path_part(name, scope, .field, origin)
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
