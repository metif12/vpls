module hir

import modules.ast { Children, TypeRef }
import modules.syntax { Element }

@[noinit]
pub struct NominalType {
pub:
	name      string @[required]
	qualifier string
}

fn NominalType.lower(node Element) ?NominalType {
	if node.kind !in [.field_declaration, .function_declaration] {
		return none
	}
	mut types := Children.new[TypeRef](node)
	head := types.next()?.nominal()?
	if types.next() != none {
		return none
	}
	root := head.path.root.text().trim_string_left('@')
	mut tail := head.path.tail
	tail.token() or { return NominalType{ name: root } }
	name := tail.token()?.text().trim_string_left('@')
	if tail.token() != none {
		return none
	}
	return NominalType{name, root}
}
