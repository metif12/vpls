module hir

import modules.ast { MemberAccess, NamePath }
import modules.syntax { Element, Walk }

struct ValueStep {
	syntax     Element
	projection ?ValueUse
}

fn (mut l BodyLowering) value(node Element, scope ScopeId,
	role ReferenceKind) ?ValueOrigin {
	mut current := node
	l.value_steps.clear()
	for {
		next := l.value_operand(current, scope) or { break }
		current = next
	}
	mut origin := l.value_root(current, scope, role)?
	for index := l.value_steps.len - 1; index >= 0; index-- {
		origin = l.value_step(index, origin, scope, role)
	}
	return origin
}

fn (mut l BodyLowering) value_operand(node Element,
	scope ScopeId) ?Element {
	if member := MemberAccess.cast(node) {
		l.value_steps << ValueStep{member.name, none}
		return member.receiver
	}
	mut children := node.children()
	if node.kind in [.group_expression, .expression_list] {
		child := children.node()?
		return if children.node() == none { child } else { none }
	}
	if node.kind == .or_expression {
		operand := l.handler(node, scope)?
		l.value_steps << ValueStep{node, ValueUse.unwrap}
		return operand
	}
	mut use := ValueUse.from(node)?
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
		l.enqueue(frame)
	}
	l.value_steps << ValueStep{node, use}
	return operand
}

fn ValueUse.from(node Element) ?ValueUse {
	mut children := node.children()
	operator := match node.kind {
		.call_expression { return ValueUse.call }
		.bracket_application { return ValueUse.application }
		.index_expression { return ValueUse.index }
		.prefix_expression, .postfix_expression { children.token()?.token }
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
	if prefix != (node.kind == .prefix_expression) { return none }
	return use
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
	frame := match body_rules[int(node.kind)] {
		.value { BodyFrame{ scope: scope, role: role, walk: node.children() } }
		else { BodyFrame.region(node, scope) }
	}
	l.enqueue(frame)
	return none
}

fn (mut l BodyLowering) value_step(index int, origin ValueOrigin,
	scope ScopeId, role ReferenceKind) ValueOrigin {
	step := l.value_steps[index]
	if use := step.projection {
		return l.project(origin, use)
	}
	kind := l.member_role(index, role)
	reference := l.path_part(step.syntax, scope, kind, origin)
	return ValueOrigin{ reference: reference }
}

fn (l &BodyLowering) member_role(index int, role ReferenceKind) ReferenceKind {
	if role != .value {
		return role
	}
	for cursor := index - 1; cursor >= 0; cursor-- {
		kind := l.value_steps[cursor].member_role() or { continue }
		return kind
	}
	return role
}

fn (s ValueStep) member_role() ?ReferenceKind {
	use := s.projection or { return ReferenceKind.value }
	return match use {
		.call { ReferenceKind.callee }
		.application, .specialize { none }
		else { ReferenceKind.value }
	}
}

fn (use ValueUse) indexed(arguments Walk) ?ValueUse {
	mut children := arguments
	argument := children.node()?
	single := children.node() == none
	indexable := single && ast.TypeRef.cast(argument) == none
	if indexable { return use }
	return if use == .application { ValueUse.specialize } else { none }
}

fn ValueUse.call_arguments(node Element) bool {
	callee := node.lookup(.member_expression) or { return true }
	mut tokens := callee.children()
	mut name := tokens.token() or { return true }
	for {
		token := tokens.token() or { break }
		name = token
	}
	implicit := match true {
		name.matches('map'), name.matches('@map') { true }
		name.matches('filter'), name.matches('@filter') { true }
		name.matches('any'), name.matches('@any') { true }
		name.matches('all'), name.matches('@all') { true }
		else { false }
	}
	if !implicit { return true }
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
