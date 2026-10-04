module hir

import modules.ast { Children, MemberAccess, NamePath }
import modules.syntax { Element }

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
		mut indices := children
		argument := indices.node()?
		single := indices.node() == none
		indexable := single && ast.TypeRef.cast(argument) == none
		if use == .index && !indexable {
			return none
		}
		if use == .application && !indexable {
			use = .specialize
		}
	}
	mut visit_arguments := use in [.application, .specialize, .index]
	if use == .call {
		implicit := BodyFrame.implicit_receiver(node) != none
		visit_arguments = !implicit || BodyFrame.explicit_argument(node)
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
	if node.kind == .prefix_expression {
		return match children.token()?.token {
			.ampersand { ValueUse.address }
			.star { ValueUse.dereference }
			else { none }
		}
	}
	if node.kind == .postfix_expression {
		return match children.token()?.token {
			.question { ValueUse.option }
			.bang { ValueUse.result }
			else { none }
		}
	}
	return match node.kind {
		.call_expression { ValueUse.call }
		.bracket_application { ValueUse.application }
		.index_expression { ValueUse.index }
		else { none }
	}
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
	mut types := Children.new[ast.TypeRef](node)
	typ := ShapedType.lower(types.next()?, outer)?
	return l.type_value(typ, scope)
}

fn (mut l BodyLowering) type_value(typ ShapedType,
	scope ScopeId) ValueOrigin {
	reference := l.path(typ.head.path, scope, .signature_type)
	l.annotations << TypeAnnotation{reference, typ.shape}
	return l.project(ValueOrigin{ reference: reference }, .typed)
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
