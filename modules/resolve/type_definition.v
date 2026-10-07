module resolve

import modules.hir { DefId, FileSource, ItemId, LocalSource }

pub fn (w &World) type_definition(source &FileSource,
	link DefinitionLink) ?DefinitionLink {
	w.source_scope(source)?
	if link.target.symbol.owner.file != source.index.file {
		return none
	}
	target := w.type_target(source, link.target)?
	return DefinitionLink{link.source, target}
}

fn (w &World) type_target(source &FileSource,
	target DefinitionTarget) ?DefinitionTarget {
	symbol := target.symbol
	class := source.classify(symbol)
	match class {
		.type_name, .structure, .enumeration { return target }
		.interface_type, .type_parameter { return target }
		.function, .method, .unknown { return none }
		.enum_member { return w.enum_type(source, symbol.owner) }
		else {}
	}
	if local := source.local(symbol) {
		mut binder := BodyBinder.new(w, source.index, local.source)
		typ := binder.local_type(local)?
		return w.nominal_target(typ.nominal.owner)
	}
	file := w.files[symbol.owner.file] or { return none }
	typ := file.types.get(symbol.owner)?
	return w.nominal_target(typ.nominal.owner)
}

fn (mut b BodyBinder) local_type(local LocalSource) ?ValueType {
	id := b.lexical.original(local.id)?
	origin := local.source.body.types.get(id)?
	mut search := MemberSearch{}
	for reference in local.source.body.uses() {
		b.target(reference, mut search) or {}
		if reference == origin.reference {
			break
		}
	}
	receiver := b.receivers.get(origin.reference)?
	projected := b.project(receiver, origin)?
	return if projected.kind == .instance { projected.typ } else { none }
}

fn (w &World) nominal_target(owner ItemId) ?DefinitionTarget {
	file := w.files[owner.file] or { return none }
	index := file.index
	item := index.item(owner)?
	name := item.names[0] or { return none }
	return w.declaration(DefId{owner, name})
}

fn (w &World) enum_type(source &FileSource, owner ItemId) ?DefinitionTarget {
	index := source.index
	mut current := owner
	mut item := index.item(current)?
	for item.kind != .enum_declaration {
		slot := item.parent
		current = index.ids[slot] or { return none }
		item = index.surface.items[slot]
	}
	return w.nominal_target(current)
}
