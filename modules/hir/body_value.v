module hir

import modules.ast { MemberAccess, NamePath }
import modules.syntax { Element }

enum ValueStepKind as u8 {
	member
	call
	address
	application
}

struct ValueStep {
	kind   ValueStepKind
	syntax Element
}

fn (mut l BodyLowering) value(node Element, scope ScopeId,
	role ReferenceKind) ?ValueOrigin {
	match node.kind {
		.member_expression, .call_expression, .group_expression {}
		.prefix_expression, .bracket_application, .expression_list {}
		else { return l.value_root(node, scope, role) }
	}
	mut current := node
	l.value_steps.clear()
	for {
		next := l.value_operand(current, scope) or { break }
		current = next
	}
	mut origin := l.value_root(current, scope, role)?
	for index := l.value_steps.len - 1; index >= 0; index-- {
		origin = l.value_step(l.value_steps[index], origin, scope, role)?
	}
	return origin
}

fn (mut l BodyLowering) value_operand(node Element,
	scope ScopeId) ?Element {
	if member := MemberAccess.cast(node) {
		l.value_steps << ValueStep{.member, member.name}
		return member.receiver
	}
	mut children := node.children()
	if node.kind in [.group_expression, .expression_list] {
		child := children.node()?
		return if children.node() == none { child } else { none }
	}
	kind := match node.kind {
		.call_expression { ValueStepKind.call }
		.bracket_application { ValueStepKind.application }
		.prefix_expression { ValueStepKind.address }
		else { return none }
	}
	if kind == .address {
		operator := children.token()?
		if operator.token != .ampersand {
			return none
		}
	}
	operand := children.node()?
	mut visit_arguments := kind == .application
	if kind == .call {
		implicit := BodyFrame.implicit_receiver(node) != none
		visit_arguments = !implicit || BodyFrame.explicit_argument(node)
	}
	if visit_arguments {
		frame := BodyFrame{ scope: scope, walk: children }
		l.enqueue(frame)
	}
	l.value_steps << ValueStep{kind, node}
	return operand
}

fn (mut l BodyLowering) value_root(node Element, scope ScopeId,
	role ReferenceKind) ?ValueOrigin {
	path := match node.kind {
		.struct_expression { return l.construction(node, scope) }
		.name, .named_type, .qualified_type { NamePath.cast(node)? }
		.member_expression, .call_expression {
			l.children(node, scope, role)
			return none
		}
		else {
			frame := BodyFrame.region(node, scope)
			l.enqueue(frame)
			return none
		}
	}
	reference := l.path(path, scope, role)
	return ValueOrigin{ reference: reference }
}

fn (mut l BodyLowering) value_step(step ValueStep, origin ValueOrigin,
	scope ScopeId, role ReferenceKind) ?ValueOrigin {
	if step.kind == .member {
		reference := l.path_part(step.syntax, scope, role, origin)
		return ValueOrigin{ reference: reference }
	}
	use := match step.kind {
		.call { ValueUse.call }
		.application { ValueUse.application }
		.address { ValueUse.instance }
		.member { return none }
	}
	if origin.use == .identity {
		return ValueOrigin{origin.reference, use}
	}
	if step.kind == .address && origin.use != .application {
		return origin
	}
	if step.kind == .call && origin.use == .application {
		return ValueOrigin{origin.reference, .call}
	}
	return none
}
