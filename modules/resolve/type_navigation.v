module resolve

import modules.hir { DefId, Span, SymbolId, TypeId }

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
	symbol    SymbolId @[required]
	selection Span     @[required]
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
		return b.world.target(origin.symbol, origin.range)
	}
	resolution := TypeBinding.find(b.names.values, reference)?
	id := resolution.definition()?
	return b.world.declaration(id)
}

pub fn (w &World) declaration(id DefId) ?DefinitionTarget {
	file := w.files[id.item.file] or { return none }
	site := file.index.declaration(id)?
	return w.target(site.id, site.selection)
}

fn (w &World) target(symbol SymbolId, selection Span) ?DefinitionTarget {
	owner := symbol.owner
	if file := w.files[owner.file] {
		origin := file.index.origin(owner)?
		return DefinitionTarget{origin.range, symbol, selection}
	}
	return none
}
