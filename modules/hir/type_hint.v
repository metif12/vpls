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
	if node.kind !in [.field_declaration, .function_declaration] {
		return none
	}
	mut types := Children.new[ast.TypeRef](node)
	typ := ShapedType.lower(types.next()?, .nominal)?
	head := typ.head
	if types.next() != none {
		return none
	}
	root := head.path.root.text().trim_string_left('@')
	mut tail := head.path.tail
	tail.token() or { return TypeHint{ name: root, shape: typ.shape } }
	name := tail.token()?.text().trim_string_left('@')
	if tail.token() != none {
		return none
	}
	return TypeHint{name, root, typ.shape}
}
