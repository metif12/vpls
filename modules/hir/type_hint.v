module hir

import modules.ast { Children }
import modules.syntax { Element }

@[noinit]
pub struct TypeHint {
pub:
	name      string @[required]
	qualifier string
	shape     TypeShape = nominal_shape
}

fn TypeHint.lower(node Element) ?TypeHint {
	match node.kind {
		.field_declaration, .function_declaration {}
		.interface_method, .type_declaration, .embedded_type {}
		else { return none }
	}
	mut types := Children.new[ast.TypeRef](node)
	typ := ShapedType.lower(types.next()?, .nominal)?
	if types.next() != none {
		return none
	}
	supported := match true {
		node.kind !in [.type_declaration, .embedded_type] { true }
		typ.head.arguments != none { false }
		TypeLayer.fallible in typ.shape.layers { false }
		else { true }
	}
	return if supported { TypeHint.from(typ) } else { none }
}

fn TypeHint.from(typ ShapedType) ?TypeHint {
	head := typ.head
	root := head.path.root.text().trim_string_left('@')
	mut tail := head.path.tail
	tail.token() or { return TypeHint{ name: root, shape: typ.shape } }
	name := tail.token()?.text().trim_string_left('@')
	if tail.token() != none {
		return none
	}
	return TypeHint{name, root, typ.shape}
}
