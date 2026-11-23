module hir

import modules.ast { Name, StaticMethod }
import modules.syntax { Element }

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

pub type TypeSource = ast.Function | ast.TypeRef

pub fn TypeRefs.lower(view TypeSource) TypeRefs {
	mut refs := TypeSites{}
	if method := StaticMethod.cast(view.syntax) {
		refs.append(method.owner)
	}
	mut nodes := view.syntax.walk()
	for {
		node := nodes.next() or { break }
		if !refs.visit(node) {
			nodes.skip_children(node)
		}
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
	match node.kind {
		.named_type, .qualified_type {
			r.append(node)
			return false
		}
		.struct_type, .union_type, .typeof_type { return false }
		.receiver, .parameter { return true }
		.declaration_parameters, .parameter_list { return true }
		.missing, .error { return true }
		else {}
	}
	return ast.TypeRef.cast(node) != none || ast.Function.cast(node) != none
}
