module ast

import modules.syntax { Element }

@[noinit]
pub struct ReflectionLoop {
pub:
	bindings Children[ast.Binding] @[required]
	iterable Element               @[required]
	body     Element               @[required]
}

pub fn ReflectionLoop.cast(node Element) ?ReflectionLoop {
	if node.kind != .comptime_for {
		return none
	}
	mut children := node.children()
	for {
		token := children.token()?
		if token.token == .kw_in {
			break
		}
	}
	iterable := children.node()?
	if iterable.kind in [.missing, .error, .comptime_block] {
		return none
	}
	body := node.lookup(.comptime_block)?
	mut tokens := body.children()
	if tokens.token()?.token != .left_brace {
		return none
	}
	return ReflectionLoop{
		bindings: Children.new[Binding](node)
		iterable: iterable
		body:     body
	}
}
