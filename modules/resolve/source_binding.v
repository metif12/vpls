module resolve

import modules.ast { DeclarationKind }
import modules.hir {
	Candidate,
	CandidateKind,
	Candidates,
	Region,
	Index,
	ItemId,
	LocalMatch,
	NameSite,
	SymbolId,
	DefinitionLink,
	DefinitionTarget,
	SymbolReference,
}
import modules.sequence { deduplicate }

@[noinit]
pub struct TypeContext {
	nearest int
pub:
	index &Index
}

pub fn TypeContext.from(index &Index, owner ItemId) ?TypeContext {
	mut slot := index.slot(owner)?
	mut nearest := -1
	for slot >= 0 {
		item := index.surface.items[slot]
		parameters := item.parameters?
		if nearest < 0 && parameters.names.len > 0 { nearest = slot }
		slot = item.parent
	}
	return TypeContext{nearest, index}
}

fn (c TypeContext) parameter(name string) ?SymbolId {
	mut slot := c.nearest
	for slot >= 0 {
		item := c.index.surface.items[slot]
		parameters := item.parameters?
		ordinal := parameters.names.index(name)
		if ordinal < 0 {
			slot = item.parent
			continue
		}
		return c.index.parameter(c.index.id(slot), ordinal)
	}
	return none
}

@[noinit]
pub struct BindingSites {
	values []hir.NameSite[hir.SymbolReference]
}

pub fn (s BindingSites) len() int {
	return s.values.len
}

pub fn (s BindingSites) at(index int) hir.NameSite[hir.SymbolReference] {
	return s.values[index]
}

fn BindingSites.order(mut group []NameSite[SymbolReference]) {
	for slot in 1 .. group.len {
		if group[slot - 1].selection.start <= group[slot].selection.start {
			continue
		}
		group.sort(a.selection.start < b.selection.start)
		return
	}
}

@[noinit]
pub struct BindingFacts {
	declarations &DeclarationKey
pub:
	names     BindingSites
	semantics &Region @[required]
}

pub fn (b BindingFacts) cache_cost() uint {
	return uint(b.names.values.cap) * sizeof(NameSite[SymbolReference])
}

pub fn (b BindingFacts) in_world(world &World) ?SourceBindings {
	if voidptr(b.declarations) != voidptr(world.facts.declarations) {
		return none
	}
	world.source_scope(b.semantics)?
	return SourceBindings{b, world}
}

pub fn (b BindingFacts) local_at(offset int) ?LocalMatch {
	site := NameSite.at(b.names.values, offset)?
	local := b.semantics.local(site.id.symbol)?
	if local.source.local(local.id).kind == .pattern { return none }
	return local.at(site.selection)
}

@[noinit]
pub struct SourceBindings {
	BindingFacts
	world &World
}

pub fn (b &SourceBindings) definition_at(offset int) ?DefinitionLink {
	site := NameSite.at(b.names.values, offset)?
	target := b.world.source_target(b.semantics, site.id.symbol)?
	return DefinitionLink{site.selection, target}
}

pub fn (b &SourceBindings) local_type(target DefinitionTarget) ?DefinitionTarget {
	symbol := target.symbol
	source := b.semantics
	local := source.local(symbol)?
	kind := local.source.local(local.id).kind
	if kind in [.type_name, .type_parameter] { return target }
	value := b.local_receiver(local)?
	return b.world.nominal_target(value.typ.nominal.owner)
}

fn (b &SourceBindings) local_receiver(local hir.LocalSource) ?MemberReceiver {
	body := local.source
	origin := body.types.get(local.id)?
	context := TypeContext.from(b.semantics.index, body.owner)
	mut binder := BodyBinder{
		world:     b.world
		body:      body
		context:   context
		receivers: []?MemberReceiver{len: body.inputs, init: none}
	}
	for id in body.uses() {
		if id.index > origin.reference.index { break }
		if b.world.control.checkpoint(id.index) { return none }
		if body.reference(id).input == 0 { continue }
		binder.target(id) or { continue }
	}
	value := binder.local_value(origin)?
	return if value.kind == .instance { value } else { none }
}

pub fn (b &SourceBindings) members(offset int, prefix string, limit int) Candidates {
	empty := Candidates{}
	site := NameSite.at(b.names.values, offset) or { return empty }
	local := b.semantics.local(site.id.symbol) or { return empty }
	receiver := b.local_receiver(local) or { return empty }
	typ := receiver.typ
	if typ.shape.dereferenced().head() != .nominal { return empty }
	w := b.world
	slot := w.member_scope(typ.nominal.owner) or { return empty }
	file := w.slots[typ.nominal.owner.file] or { return empty }
	names := w.scope_names(slot, file) or { return empty }
	caller := w.slots[local.source.owner.file] or { return empty }
	base := MemberQuery{
		module_id: caller.module
		primary:   .field
		secondary: .method
	}
	start := names.lower_bound(prefix)
	mut items := []Candidate{}
	mut previous := ''
	for i in start .. names.entries.len {
		if w.control.checkpoint(i) { return empty }
		name := names.entries[i].name
		if !name.starts_with(prefix) { break }
		if name == previous { continue }
		previous = name
		query := MemberQuery{ ...base, name: name }
		found := query.resolve(w, typ.nominal, true) or { continue }
		if items.len == limit { return Candidates{items, true} }
		method := found.kind == .method
		kind := if method { CandidateKind.method } else { .field }
		items << Candidate{name, kind}
	}
	return Candidates{items, false}
}

pub struct NameQuery {
pub:
	source &Region @[required]
	name   string
}

pub fn (q NameQuery) candidates(w &World) !BindingSites {
	source := q.source
	control := w.control
	w.source_scope(source) or {
		return error('body source belongs to a different world snapshot')
	}
	start, end := source.slots()
	mut count := end - start
	mut inputs := 0
	for body in source.bodies {
		inputs = int_max(inputs, body.inputs)
		if q.name != '' { continue }
		count += body.locals.len + body.references.len
	}
	mut binder := SourceBinder{
		world:     w
		source:    source
		name:      q.name
		sites:     []hir.NameSite[hir.SymbolReference]{cap: count}
		receivers: []?MemberReceiver{len: inputs, init: none}
	}
	mut first, mut limit := 0, 0
	for slot in start .. end {
		control.check()!
		range := source.index.surface.origins[slot].range
		if q.name == '' && range.start >= limit {
			BindingSites.order(mut binder.sites[first..])
			first = binder.sites.len
			limit = range.end
		}
		binder.collect(slot)
		binder.declare(slot)
	}
	control.check()!
	if q.name == '' {
		BindingSites.order(mut binder.sites[first..])
		deduplicate(mut binder.sites)
	}
	return BindingSites{binder.sites}
}

pub fn (w &World) bind_source(source &Region) !SourceBindings {
	query := NameQuery{ source: source }
	names := query.candidates(w)!
	facts := BindingFacts{
		declarations: w.facts.declarations
		semantics:    source
		names:        names
	}
	return SourceBindings{facts, w}
}

struct SourceBinder {
	name   string
	world  &World
	source &Region
mut:
	receivers []?MemberReceiver
	body      int
	fragment  int
	sites     []hir.NameSite[hir.SymbolReference]
}

fn (mut b SourceBinder) collect(slot int) {
	owner := b.source.index.id(slot)
	bodies := b.source.bodies
	has_body := b.body < bodies.len && bodies[b.body].owner == owner
	fragments := b.source.fragments
	types := b.fragment < fragments.len && fragments[b.fragment].owner == owner
	parameters := b.source.index.surface.items[slot].parameters
	count := if names := parameters { names.names.len } else { 0 }
	if !has_body && !types && count == 0 {
		return
	}
	context := TypeContext.from(b.source.index, owner)
	if has_body {
		active := bodies[b.body]
		for i in 0 .. active.inputs { b.receivers[i] = none }
		mut binder := BodyBinder{b.world, active, context, b.receivers}
		b.body++
		binder.collect(mut b)
		if b.name == '' { binder.locals(mut b) }
	}
	b.types(owner, context)
	if context == none || b.name != '' { return }
	for ordinal in 0 .. count {
		symbol := b.source.index.parameter(owner, ordinal) or { continue }
		target := b.world.definition(symbol) or { continue }
		b.sites << target.binding(target.selection, b.source.index.file)
	}
}

fn (mut b SourceBinder) declare(slot int) {
	index := b.source.index
	item := index.surface.items[slot]
	if item.kind != .embedded_type {
		DeclarationKind.from(item.kind) or { return }
	}
	for ordinal, name in item.names {
		if name == '_' || name.contains('.') || !name.ends_with(b.name) {
			continue
		}
		symbol := index.declaration(index.id(slot), ordinal) or { continue }
		target := index.definition(symbol) or { continue }
		b.sites << target.binding(target.selection, index.file)
	}
}

fn (mut b SourceBinder) types(owner ItemId, context ?TypeContext) {
	for b.fragment < b.source.fragments.len {
		fragment := b.source.fragments[b.fragment]
		if fragment.owner != owner {
			return
		}
		b.fragment++
		valid := context or { continue }
		b.type_sites(fragment.references, valid)
	}
}

fn (mut b SourceBinder) type_sites(references hir.TypeRefs, context TypeContext) {
	for site in references.sites {
		if !site.id.ends_with(b.name) { continue }
		target := b.world.type_name(context, site.id) or { continue }
		b.sites << target.binding(site.selection, b.source.index.file)
	}
}

fn (w &World) source_scope(source &Region) ?FileScope {
	file := w.scope(source.index.file) or { return none }
	if voidptr(file.index) != voidptr(source.index) {
		return none
	}
	return file
}
