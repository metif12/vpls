module hir

import modules.ast { Initializer }
import modules.syntax { Element, Walk }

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
	condition := BodyFrame{ scope: scope, walk: initializer.values }
	positive := l.scope(scope, .inherit)
	l.bindings(initializer.names, .guard, positive)
	success := BodyFrame.region(block, positive)
	failure := children.node() or {
		steps := [condition, success]!
		l.schedule(steps)
		return
	}
	negative := l.scope(scope, .inherit)
	l.locals << Local{'err', negative, l.references.len, .implicit}
	recovery := BodyFrame.region(failure, negative)
	steps := [condition, success, recovery]!
	l.schedule(steps)
}

fn (mut l BodyLowering) handler(node Element, scope ScopeId) {
	mut children := node.children()
	operand := children.node() or { return }
	block := if operand.kind == .block {
		operand
	} else {
		children.seek(.block) or { return }
	}
	inner := l.scope(scope, .inherit)
	l.locals << Local{'err', inner, l.references.len, .implicit}
	handler := BodyFrame.region(block, inner)
	if operand.kind == .block {
		l.enqueue(handler)
		return
	}
	expression := BodyFrame{ scope: scope, walk: Walk.single(operand) }
	steps := [expression, handler]!
	l.schedule(steps)
}
