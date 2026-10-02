module ast

import modules.syntax { Element, Walk }

@[noinit]
pub struct SelectArm {
pub:
	head    Walk    @[required]
	body    Element @[required]
	binding ?Binding
}

pub fn SelectArm.cast(node Element) ?SelectArm {
	if node.kind != .select_branch {
		return none
	}
	body := node.lookup(.block)?
	head := node.prefix(.block)
	mut children := node.children()
	first := children.node()?
	if first.kind != .local_declaration {
		return SelectArm{ head: head, body: body }
	}
	initializer := Initializer.cast(first)?
	return SelectArm{
		head:    initializer.values
		body:    body
		binding: Binding.receive(initializer)
	}
}

fn Binding.receive(initializer Initializer) ?Binding {
	mut values := initializer.values
	receive := values.node()?
	if receive.kind != .prefix_expression {
		return none
	}
	mut operands := receive.children()
	if operands.token()?.token != .arrow {
		return none
	}
	channel := operands.node()?
	if channel.kind in [.missing, .error] {
		return none
	}
	return Binding.cast(initializer.names)
}

@[noinit]
pub struct AssemblyOperand {
pub:
	syntax Element @[required]
}

pub fn AssemblyOperand.cast(node Element) ?AssemblyOperand {
	if node.kind != .asm_constraint {
		return none
	}
	mut children := node.children()
	for {
		token := children.token()?
		if token.token == .left_paren {
			break
		}
	}
	return AssemblyOperand{children.node()?}
}
