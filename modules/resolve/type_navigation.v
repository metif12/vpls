module resolve

import modules.hir { ItemId, Span, TypeId }

@[noinit]
pub struct DefinitionLink {
pub:
	source Span             @[required]
	target DefinitionTarget @[required]
}

@[noinit]
pub struct DefinitionTarget {
	extent Span @[required]
pub:
	owner     ItemId @[required]
	selection Span   @[required]
}

pub fn (t DefinitionTarget) range() Span {
	return t.extent
}

pub fn (b &TypeBindings) definition_at(offset int) ?DefinitionLink {
	source := b.references.name_at(offset)?
	target := b.target(source.reference)?
	return DefinitionLink{source.selection, target}
}

pub fn (b &TypeBindings) target(reference TypeId) ?DefinitionTarget {
	if parameter := TypeBinding.find(b.parameters.values, reference) {
		origin := b.context.parameter(parameter).origin?
		return b.world.target(origin.owner, origin.range)
	}
	resolution := TypeBinding.find(b.names.values, reference)?
	id := resolution.definition()?
	selection := b.world.selection(id)?
	return b.world.target(id.item, selection)
}

fn (w &World) target(owner ItemId, selection Span) ?DefinitionTarget {
	if file := w.files[owner.file] {
		origin := file.index.origin(owner)?
		return DefinitionTarget{origin.range, owner, selection}
	}
	return none
}
