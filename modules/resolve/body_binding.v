module resolve

import modules.hir { FileSource, NameSite, Reference, ReferenceId }
import modules.vfs { FileId }

@[noinit]
pub struct BodyBindings {
	sites []NameSite[DefinitionTarget]
}

struct BodyBinder {
	world   &World
	lexical Lexical
mut:
	next  int
	heads map[string]int
}

pub fn (w &World) bind_bodies(source &FileSource) !BodyBindings {
	w.source_scope(source) or {
		return error('body source belongs to a different world snapshot')
	}
	mut sites := []NameSite[DefinitionTarget]{}
	for body in source.bodies {
		lexical := Lexical.new(body)
		w.body_sites(lexical, mut sites)
	}
	sites.sort(a.selection.start < b.selection.start)
	return BodyBindings{sites}
}

fn (w &World) body_sites(l &Lexical,
	mut sites []NameSite[DefinitionTarget]) {
	for site in l.source.locals {
		target := l.local_target(site.id) or { continue }
		sites << NameSite[DefinitionTarget]{target, site.selection}
	}
	mut binder := BodyBinder{ world: w, lexical: *l }
	for site in l.source.references {
		target := binder.target(site.id) or { continue }
		sites << NameSite[DefinitionTarget]{target, site.selection}
	}
}

fn (mut b BodyBinder) target(id ReferenceId) ?DefinitionTarget {
	l := &b.lexical
	b.advance(id)
	reference := l.source.body.reference(id)
	name := if reference.qualifier.len > 0 {
		reference.qualifier
	} else {
		reference.name
	}
	first := l.visible(id, b.heads[name]) or {
		return b.world.module_target(l.source.owner.file, reference)
	}
	if reference.qualifier.len > 0 {
		return none
	}
	local := l.binding(id, first)?
	return l.local_target(local)
}

fn (mut b BodyBinder) advance(reference ReferenceId) {
	l := &b.lexical
	for b.next < l.entries.len {
		entry := l.entries[b.next]
		local := l.source.body.local(entry.id)
		if !local.precedes(reference) {
			break
		}
		b.next++
		b.heads[local.name] = b.next
	}
}

fn (w &World) module_target(file FileId,
	reference Reference) ?DefinitionTarget {
	if reference.kind == .capture {
		return none
	}
	name := reference.name
	qualifier := reference.qualifier
	if qualifier in ['C', 'JS', '_'] || name == '_' {
		return none
	}
	if reference.kind == .type_name && name in builtin_types {
		return none
	}
	found := if qualifier.len == 0 {
		w.unqualified(file, name)
	} else {
		w.qualified(file, qualifier, name)
	}
	if !found.complete || found.definitions.len != 1 {
		return none
	}
	definition := found.definitions[0]
	if reference.kind == .type_name && !definition.is_type() {
		return none
	}
	return w.target(definition.id.item, w.selection(definition.id)?)
}

pub fn (b &BodyBindings) definition_at(offset int) ?DefinitionLink {
	site := NameSite.at(b.sites, offset)?
	return DefinitionLink{site.selection, site.id}
}
