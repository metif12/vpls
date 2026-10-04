module resolve

import modules.ast { DeclarationKind }
import modules.hir { DefId, FileSource, NameSite }

@[noinit]
pub struct SourceBindings {
	declarations int
pub:
	names Entries[NameSite[DefinitionTarget]]
}

pub fn (w &World) bind_source(source &FileSource) !SourceBindings {
	mut sites := []NameSite[DefinitionTarget]{}
	w.collect_bodies(source, mut sites)!
	for fragment in source.fragments {
		w.type_sites(source, fragment, mut sites)
	}
	sites.sort(a.selection.start < b.selection.start)
	mut declarations := []NameSite[DefinitionTarget]{}
	for slot, _ in source.index.ids {
		w.declaration_sites(source, slot, mut declarations)
		w.parameter_sites(source, slot, mut declarations)
	}
	declarations.sort(a.selection.start < b.selection.start)
	boundary := sites.len
	sites << declarations
	return SourceBindings{
		declarations: boundary
		names:        Entries.from(sites)
	}
}

fn (w &World) declaration_sites(source &FileSource, slot int,
	mut sites []NameSite[DefinitionTarget]) {
	index := source.index
	item := index.surface.items[slot]
	if item.kind != .embedded_type {
		DeclarationKind.from(item.kind) or { return }
	}
	for name in item.names {
		if name == '_' || name.contains('.') {
			continue
		}
		target := w.declaration(DefId{index.ids[slot], name}) or {
			continue
		}
		sites << NameSite[DefinitionTarget]{target, target.selection}
	}
}

fn (w &World) parameter_sites(source &FileSource, slot int,
	mut sites []NameSite[DefinitionTarget]) {
	item := source.index.surface.items[slot]
	parameters := match item.parameters {
		hir.ParameterList { item.parameters }
		hir.ParameterError { return }
	}
	if parameters.len() == 0 {
		return
	}
	owner := source.index.ids[slot]
	context := TypeContext.from(source.index, owner) or { return }
	for parameter in context.parameters {
		origin := parameter.origin or { continue }
		if origin.symbol.owner != owner {
			continue
		}
		target := w.target(origin.symbol, origin.range) or { continue }
		sites << NameSite[DefinitionTarget]{target, origin.range}
	}
}

fn (w &World) type_sites(source &FileSource, fragment hir.TypeFragment,
	mut sites []NameSite[DefinitionTarget]) {
	context := TypeContext.from(source.index, fragment.owner) or { return }
	bindings := w.bind_types(context, fragment.references)
	for name in fragment.references.names {
		target := bindings.target(name.reference) or { continue }
		sites << NameSite[DefinitionTarget]{target, name.selection}
	}
}

pub fn (b &SourceBindings) definition_at(offset int) ?DefinitionLink {
	sites := b.names.values
	primary := sites[..b.declarations]
	site := NameSite.at(primary, offset) or {
		NameSite.at(sites[b.declarations..], offset)?
	}
	return DefinitionLink{site.selection, site.id}
}
