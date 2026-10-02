module hir

import modules.ast { AssemblyOperand, SelectArm }
import modules.syntax { Element }

fn (mut l BodyLowering) select_arm(node Element, parent ScopeId) {
	arm := SelectArm.cast(node) or { return }
	scope := l.scope(parent, .inherit)
	if binding := arm.binding {
		l.binding(binding, .receive, scope)
	}
	condition := BodyFrame{ scope: parent, walk: arm.head }
	body := BodyFrame.region(arm.body, scope)
	steps := [condition, body]!
	l.schedule(steps)
}

fn (mut l BodyLowering) assembly_operand(node Element, scope ScopeId) {
	operand := AssemblyOperand.cast(node) or { return }
	frame := BodyFrame.region(operand.syntax, scope)
	l.enqueue(frame)
}
