module hir

import modules.ast { Children, TypeRef }

pub struct ResultSlot {
pub:
	index int
	arity int = 1
}

pub struct ResultTypes {
pub:
	layer LayerKind
	parts []?&TypeHint
}

pub fn (r &ResultTypes) at(slot ResultSlot) ?&TypeHint {
	if slot.arity != r.parts.len { return none }
	return r.parts[slot.index] or { none }
}

struct ResultList {
	layer LayerKind
	items Children[TypeRef]
}

fn ResultList.read(typ TypeRef) ?ResultList {
	mut node := typ.syntax
	layer := match node.kind {
		.option_type { LayerKind.optional }
		.result_type { .fallible }
		.parenthesized_type { .nominal }
		else { return none }
	}
	if layer != .nominal { node = Children.new[TypeRef](node).only()?.syntax }
	if node.kind != .parenthesized_type || node.after(.comma) == none {
		return none
	}
	return ResultList{layer, Children.new[TypeRef](node)}
}

fn (mut t TypeTemplates) returns(typ TypeRef) ?DeclarationType {
	tuple := ResultList.read(typ) or {
		hint := t.template(typ)?
		return DeclarationType(hint)
	}
	mut hints := []?&TypeHint{}
	for part in tuple.items { hints << t.template(part) }
	return DeclarationType(&ResultTypes{tuple.layer, hints})
}
