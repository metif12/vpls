module ast

import modules.syntax { Element }

@[noinit]
pub struct EmbeddedType {
pub:
	name Element @[required]
}

pub fn EmbeddedType.cast(node Element) ?EmbeddedType {
	if node.kind != .embedded_type {
		return none
	}
	mut types := Children.new[TypeRef](node)
	mut typ := types.next()?
	for typ.syntax.kind == .reference_type {
		mut children := typ.children()
		typ = children.next()?
	}
	head := NominalHead.cast(typ.syntax)?
	mut name := head.path.root
	mut tail := head.path.tail
	for {
		tail.token() or { break }
		name = tail.token()?
	}
	return EmbeddedType{name}
}
