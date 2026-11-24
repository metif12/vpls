module hir

import modules.ast { Name, StaticMethod }
import modules.syntax { Element, Tree }

pub struct TypeReference {
pub:
	index    &Index @[required]
	owner    ItemId @[required]
	range    Span   @[required]
	spelling string @[required]
}

@[noinit]
pub struct TypeRefs {
pub:
	sites []NameSite[string]
}

@[noinit]
struct DeclarationHeader {
	syntax Element
}

pub type TypeSource = DeclarationHeader | ast.Function | ast.TypeRef

pub fn (index &Index) signature_types(owner ItemId, tree &Tree) ?TypeRefs {
	slot := index.slot(owner)?
	span := index.surface.origins[slot].range
	node := span.exact(tree, index.surface.items[slot].kind)?
	return TypeRefs.lower(DeclarationHeader{node})
}

pub fn TypeRefs.lower(view TypeSource) TypeRefs {
	root := view.syntax
	mut refs := TypeSites{}
	if method := StaticMethod.cast(root) {
		refs.append(method.owner)
	}
	mut nodes := root.walk()
	if view !is ast.TypeRef { nodes.next() }
	for {
		node := nodes.next() or { break }
		if refs.visit(node) { continue }
		nodes.skip_children(node)
	}
	return TypeRefs{refs}
}

type TypeSites = []NameSite[string]

fn (mut r TypeSites) append(node Element) {
	name, last := Name.spelling(node) or { return }
	if !last.token.is_word() { return }
	span := Span{last.start, last.end}
	r << NameSite[string]{name.text(), span}
}

fn (mut r TypeSites) visit(node Element) bool {
	if node.kind in [.named_type, .qualified_type] {
		r.append(node)
		return false
	}
	return match node.kind {
		.struct_type, .union_type, .typeof_type { false }
		.receiver, .parameter, .implements_clause { true }
		.generic_parameter, .generic_parameters { true }
		.declaration_parameters, .parameter_list { true }
		.missing, .error { true }
		else { ast.TypeRef.cast(node) != none }
	}
}
