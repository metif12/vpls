module resolve

import modules.hir { BodySource, NameSite, Reference, ReferenceId, Span }

struct BodyBinder {
	world   &World
	lexical Lexical
	context ?TypeContext
mut:
	receivers hir.ReferenceMap[MemberReceiver]
}

fn (w &World) collect_bodies(source &hir.FileSource,
	mut sites []NameSite[DefinitionTarget]) ! {
	w.source_scope(source) or {
		return error('body source belongs to a different world snapshot')
	}
	mut search := MemberSearch{}
	for body in source.bodies {
		mut binder := BodyBinder.new(w, source.index, body)
		binder.collect(mut sites, mut search)
	}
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
		receivers: hir.ReferenceMap.new[MemberReceiver](body.body)
	}
}

fn (mut b BodyBinder) collect(mut sites []NameSite[DefinitionTarget],
	mut search MemberSearch) {
	l := &b.lexical
	mut origins := hir.ReferenceMap.new[Span](l.source.body)
	for site in l.source.references {
		origins.set(site.id, site.selection)
	}
	for site in l.source.locals {
		target := b.local_target(site.id) or { continue }
		sites << NameSite[DefinitionTarget]{target, site.selection}
	}
	for id in l.source.body.uses() {
		target := b.target(id, mut search) or { continue }
		selection := origins.get(id) or { continue }
		sites << NameSite[DefinitionTarget]{target, selection}
	}
}

fn (mut b BodyBinder) target(id ReferenceId,
	mut search MemberSearch) ?DefinitionTarget {
	reference := b.lexical.source.body.reference(id)
	receiver := reference.receiver or {
		return b.unqualified(id, reference)
	}
	context := b.context?
	target := b.receivers.get(receiver.reference) or {
		return b.imported(id, receiver, reference)
	}
	projected := b.project(target, receiver)?
	definition := b.world.member_definition(
		context.file,
		projected,
		reference,
		mut search,
	)?
	return b.definition(id, definition)
}

fn (mut b BodyBinder) unqualified(id ReferenceId,
	reference Reference) ?DefinitionTarget {
	l := &b.lexical
	first := l.visible(id, reference.name) or {
		return b.module_target(id, reference)
	}
	local := l.binding(id, first)?
	original := l.original(local)?
	target := b.local_target(original)?
	origin := l.source.body.types.get(original) or { return target }
	typ := b.receivers.get(origin.reference) or { return target }
	projected := b.project(typ, origin) or { return target }
	if projected.kind in [.instance, .callable] {
		b.receivers.set(id, projected)
	}
	return target
}

fn (b &BodyBinder) local_target(id hir.LocalId) ?DefinitionTarget {
	target := b.lexical.local_target(id)?
	local := b.lexical.source.body.local(id)
	if local.kind != .type_parameter {
		return target
	}
	context := b.context or { return target }
	parameter := context.slots[local.name] or { return target }
	origin := context.parameter(parameter).origin or { return target }
	if origin.range != target.selection {
		return target
	}
	return b.world.target(origin.symbol, origin.range)
}

fn (b &BodyBinder) project(receiver MemberReceiver,
	origin hir.ValueOrigin) ?MemberReceiver {
	mut projected := receiver
	for use in b.lexical.source.body.projections(origin) {
		projected = b.world.project(projected, use)?
	}
	return projected
}

fn (mut b BodyBinder) imported(id ReferenceId, receiver hir.ValueOrigin,
	reference Reference) ?DefinitionTarget {
	l := &b.lexical
	root := l.source.body.reference(receiver.reference)
	if !receiver.plain() || root.receiver != none {
		return none
	}
	if reference.kind in [.field, .layout_field] {
		return none
	}
	if l.visible(receiver.reference, root.name) != none {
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

fn (mut b BodyBinder) module_target(id ReferenceId,
	reference Reference) ?DefinitionTarget {
	if reference.kind == .capture {
		return none
	}
	context := b.context?
	name := reference.name
	if parameter := context.slots[name] {
		origin := context.parameter(parameter).origin?
		return b.world.target(origin.symbol, origin.range)
	}
	if name == '_' {
		return none
	}
	is_type := reference.kind in [.type_name, .signature_type]
	if is_type && name in builtin_types {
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
	if kind in [.type_name, .signature_type] && !definition.is_type() {
		return none
	}
	return b.definition(id, definition)
}

fn (mut b BodyBinder) definition(id ReferenceId,
	definition Definition) ?DefinitionTarget {
	owner := definition.id.item
	target := b.world.declaration(definition.id)?
	if nominal := Nominal.from(definition) {
		shape := b.lexical.source.body.annotation(id)
		typ := ValueType{nominal, shape}
		b.receivers.set(id, MemberReceiver{typ, .type_name})
		return target
	}
	file := b.world.files[owner.file] or { return target }
	typ := file.types.get(owner) or { return target }
	kind := if definition.kind in [.function, .method] {
		ReceiverKind.callable
	} else {
		ReceiverKind.instance
	}
	b.receivers.set(id, MemberReceiver{typ, kind})
	return target
}
