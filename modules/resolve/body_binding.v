module resolve

import modules.hir { BodySource, FileSource, NameSite, Reference, ReferenceId }

@[noinit]
pub struct BodyBindings {
	sites []NameSite[DefinitionTarget]
}

struct BodyBinder {
	world   &World
	lexical Lexical
	context ?TypeContext
mut:
	next      int
	heads     map[string]int
	receivers hir.ReferenceMap[Nominal]
}

pub fn (w &World) bind_bodies(source &FileSource) !BodyBindings {
	w.source_scope(source) or {
		return error('body source belongs to a different world snapshot')
	}
	mut sites := []NameSite[DefinitionTarget]{}
	for body in source.bodies {
		mut binder := BodyBinder.new(w, source.index, body)
		binder.collect(mut sites)
	}
	sites.sort(a.selection.start < b.selection.start)
	return BodyBindings{sites}
}

fn BodyBinder.new(world &World, index &hir.Index, body BodySource) BodyBinder {
	lexical := Lexical.new(body)
	context := if value := TypeContext.from(index, body.owner) {
		?TypeContext(value)
	} else {
		none
	}
	return BodyBinder{
		world:     world
		lexical:   lexical
		context:   context
		receivers: hir.ReferenceMap.new[Nominal](body.body)
	}
}

fn (mut b BodyBinder) collect(mut sites []NameSite[DefinitionTarget]) {
	l := &b.lexical
	for site in l.source.locals {
		target := l.local_target(site.id) or { continue }
		sites << NameSite[DefinitionTarget]{target, site.selection}
	}
	for site in l.source.references {
		target := b.target(site.id) or { continue }
		sites << NameSite[DefinitionTarget]{target, site.selection}
	}
}

fn (mut b BodyBinder) target(id ReferenceId) ?DefinitionTarget {
	b.advance(id)
	reference := b.lexical.source.body.reference(id)
	receiver := reference.receiver or { return b.unqualified(id, reference) }
	context := b.context?
	target := b.receivers.get(receiver) or {
		return b.imported(id, receiver, reference)
	}
	return b.world.member_target(context.file, target, reference)
}

fn (mut b BodyBinder) unqualified(id ReferenceId,
	reference Reference) ?DefinitionTarget {
	l := &b.lexical
	first := l.visible(id, b.heads[reference.name]) or {
		return b.module_target(id, reference)
	}
	local := l.binding(id, first)?
	return l.local_target(local)
}

fn (mut b BodyBinder) imported(id ReferenceId, receiver ReferenceId,
	reference Reference) ?DefinitionTarget {
	l := &b.lexical
	root := l.source.body.reference(receiver)
	if root.receiver != none || reference.kind in [.field, .layout_field] {
		return none
	}
	if l.visible(receiver, b.heads[root.name]) != none {
		return none
	}
	context := b.context?
	if root.name in context.slots || root.name in ['C', 'JS', '_'] {
		return none
	}
	shadowed := b.world.lookup(context.file, root.name)
	if !shadowed.complete || shadowed.definitions.len > 0 {
		return none
	}
	found := b.world.qualified(context.file, root.name, reference.name)
	return b.declaration(id, found, reference.kind)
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

fn (mut b BodyBinder) module_target(id ReferenceId,
	reference Reference) ?DefinitionTarget {
	if reference.kind == .capture {
		return none
	}
	context := b.context?
	name := reference.name
	if parameter := context.slots[name] {
		origin := context.parameter(parameter).origin?
		return b.world.target(origin.owner, origin.range)
	}
	if name == '_' {
		return none
	}
	if reference.kind == .type_name && name in builtin_types {
		return none
	}
	found := b.world.unqualified(context.file, name)
	return b.declaration(id, found, reference.kind)
}

fn (mut b BodyBinder) declaration(id ReferenceId, found Resolution,
	kind hir.ReferenceKind) ?DefinitionTarget {
	if !found.complete || found.definitions.len != 1 {
		return none
	}
	definition := found.definitions[0]
	if kind == .type_name && !definition.is_type() {
		return none
	}
	selection := b.world.selection(definition.id)?
	target := b.world.target(definition.id.item, selection)?
	if nominal := Nominal.from(definition) {
		b.receivers.set(id, nominal)
	}
	return target
}

pub fn (b &BodyBindings) definition_at(offset int) ?DefinitionLink {
	site := NameSite.at(b.sites, offset)?
	return DefinitionLink{site.selection, site.id}
}
