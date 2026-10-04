module hir

import modules.ast { Initializer }
import modules.syntax { Element }

fn (mut l BodyLowering) branch(node Element, scope ScopeId) {
	guard := node.lookup(.guard_expression) or {
		frame := BodyFrame{ scope: scope, walk: node.children() }
		l.enqueue(frame)
		return
	}
	initializer := Initializer.cast(guard) or { return }
	mut children := node.children()
	children.seek(.guard_expression) or { return }
	block := children.seek(.block) or { return }
	positive := l.scope(scope, .inherit)
	start := l.locals.len
	l.bindings(initializer.names, .guard, positive)
	end := l.locals.len
	if failure := children.node() {
		negative := l.scope(scope, .inherit)
		l.locals << Local{'err', negative, l.references.len, .implicit}
		recovery := BodyFrame.region(failure, negative)
		l.enqueue(recovery)
	}
	success := BodyFrame.region(block, positive)
	l.enqueue(success)
	expression := initializer.value() or {
		condition := BodyFrame{ scope: scope, walk: initializer.values }
		l.enqueue(condition)
		return
	}
	origin := l.value(expression, scope, .value) or { return }
	typ := l.project(origin, .unwrap)
	l.local_types(start, end, typ)
}

fn (mut l BodyLowering) handler(node Element, scope ScopeId) ?Element {
	mut children := node.children()
	operand := children.node()?
	block := children.seek(.block)?
	inner := l.scope(scope, .inherit)
	l.locals << Local{'err', inner, l.references.len, .implicit}
	handler := BodyFrame.region(block, inner)
	l.enqueue(handler)
	return operand
}
