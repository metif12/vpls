module hir

import modules.ast { Name, StaticMethod }
import modules.syntax { Element, Tree }

pub struct HeaderReference {
pub:
	index    &Index @[required]
	owner    ItemId @[required]
	range    Span   @[required]
	spelling string @[required]
}

@[noinit]
pub struct DeclarationHeader {
pub:
	syntax Element
}

@[noinit]
pub struct HeaderRefs {
pub:
	sites []NameSite[string]
}

pub type HeaderSource = DeclarationHeader | ast.Function | ast.TypeRef

pub fn (index &Index) header_refs(owner ItemId, tree &Tree) ?HeaderRefs {
	slot := index.slot(owner)?
	span := index.surface.origins[slot].range
	node := span.exact(tree, index.surface.items[slot].kind)?
	return HeaderRefs.lower(DeclarationHeader{node})
}

pub fn HeaderRefs.lower(view HeaderSource) HeaderRefs {
	root := view.syntax
	mut refs := HeaderSites{}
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
	return HeaderRefs{refs}
}

type HeaderSites = []NameSite[string]

fn (mut r HeaderSites) append(node Element) {
	name := Name.spelling(node) or { return }
	last := name.last
	if !last.kind.is_word() { return }
	span := Span{last.start, last.end}
	r << NameSite[string]{name.borrowed_text(), span}
}

fn (mut r HeaderSites) visit(node Element) bool {
	if node.kind == .import_symbols {
		mut words := node.children()
		for {
			word := words.token() or { break }
			r.append(word)
		}
		return false
	}
	if node.kind in [.named_type, .qualified_type] {
		r.append(node)
		return false
	}
	return match node.kind {
		.struct_type, .union_type, .typeof_type { false }
		.import_spec, .receiver, .parameter, .implements_clause { true }
		.generic_parameter, .generic_parameters { true }
		.declaration_parameters, .parameter_list { true }
		.missing, .error { true }
		else { ast.TypeRef.cast(node) != none }
	}
}
