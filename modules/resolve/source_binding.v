module resolve

import modules.ast { DeclarationKind }
import modules.hir {
	Region,
	Span,
	Index,
	ItemId,
	LocalMatch,
	NameSite,
	SymbolId,
	DefinitionLink,
	DefinitionTarget,
	SymbolReference,
}
import modules.sequence { deduplicate, partition_point }

@[noinit]
pub struct TypeContext {
	slot    int
	nearest int
pub:
	index &Index
}

pub fn TypeContext.from(index &Index, owner ItemId) ?TypeContext {
	first := index.slot(owner)?
	mut slot := first
	mut nearest := -1
	for slot >= 0 {
		item := index.surface.items[slot]
		parameters := item.parameters?
		if nearest < 0 && parameters.names.len > 0 { nearest = slot }
		slot = item.parent
	}
	return TypeContext{first, nearest, index}
}

fn (c TypeContext) item() &hir.Item {
	return &c.index.surface.items[c.slot]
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

fn (c TypeContext) receiver_parameter(name string) bool {
	method := c.item().method or { return false }
	receiver := method.receiver
	if receiver.name == name && name.len == 1 { return true }
	return receiver.arguments.terms.any(it.qualifier == '' && it.name == name)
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

pub fn (s BindingSites) within(range Span) BindingSites {
	if range.start >= range.end { return BindingSites{} }
	start := NameSite.first_at(s.values, range.start)
	before := fn (site NameSite[SymbolReference], end int) bool {
		return site.selection.start < end
	}
	end := partition_point(s.values, range.end, before)
	return BindingSites{s.values[start..end]}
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

struct TypedLocal {
	body &hir.Body
	id   hir.LocalId
	typ  ValueType
}

fn (v TypedLocal) before(site hir.LocalSource) bool {
	owner := site.source.owner
	if v.body.owner != owner { return v.body.owner < owner }
	return v.id < site.id
}

@[noinit]
pub struct BindingFacts {
	declarations &DeclarationKey
	inferred     []TypedLocal
pub:
	names     BindingSites
	semantics &Region @[required]
}

pub fn (b BindingFacts) cache_cost() uint {
	names := uint(b.names.values.cap) * sizeof(NameSite[SymbolReference])
	return names + uint(b.inferred.cap) * sizeof(TypedLocal)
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
	if b.world.control.checkpoint(0) { return none }
	symbol := target.symbol
	source := b.semantics
	local := source.local(symbol)?
	kind := local.source.local(local.id).kind
	if kind in [.type_name, .type_parameter] { return target }
	typ := b.inferred_type(local)?
	head := typ.head
	if head is TypeParameter {
		index := b.world.scope(head.owner.file)?.index
		return index.definition(index.parameter(head.owner, head.slot)?)
	}
	return b.world.nominal_target(typ.nominal()?.owner)
}

fn (b &SourceBindings) inferred_type(local hir.LocalSource) ?ValueType {
	slot := partition_point(b.inferred, local, TypedLocal.before)
	entry := b.inferred[slot] or { return none }
	if entry.body.owner != local.source.owner { return none }
	if entry.id != local.id { return none }
	return entry.typ
}

pub fn (b &SourceBindings) local_label(site hir.LocalSource) ?string {
	if site.has_explicit_type() { return none }
	mut labels := TypeLabels{ world: b.world, index: b.semantics.index }
	return labels.format(b.inferred_type(site)?)
}

pub struct NameQuery {
pub:
	source &Region @[required]
	name   string
}

pub fn (q NameQuery) candidates(w &World) !BindingSites {
	mut scratch := BindingBuffer{}
	return q.bind(w, mut scratch)!.names
}

fn (q NameQuery) bind(w &World, mut scratch BindingBuffer) !BindingFacts {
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
	if inputs > scratch.receivers.len {
		scratch.receivers = []?MemberReceiver{len: inputs, init: none}
	}
	mut binder := SourceBinder{
		BindingBuffer: scratch
		world:         w
		source:        source
		name:          q.name
		sites:         []hir.NameSite[hir.SymbolReference]{cap: count}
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
	return BindingFacts{
		declarations: w.facts.declarations
		semantics:    source
		names:        BindingSites{binder.sites}
		inferred:     binder.inferred
	}
}

pub fn (w &World) bind_source(source &Region) !SourceBindings {
	mut buffer := BindingBuffer{}
	return buffer.bind(w, source)
}

pub enum BindingDetail as u8 {
	names
	local_types
}

pub struct BindingBuffer {
pub:
	detail BindingDetail = .local_types
mut:
	receivers []?MemberReceiver
}

pub fn (mut buffer BindingBuffer) bind(w &World, source &Region) !SourceBindings {
	query := NameQuery{ source: source }
	return SourceBindings{query.bind(w, mut buffer)!, w}
}

struct SourceBinder {
	BindingBuffer
	name   string
	world  &World
	source &Region
mut:
	inferred []TypedLocal
	body     int
	fragment int
	sites    []hir.NameSite[hir.SymbolReference]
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

fn (mut b SourceBinder) type_sites(references hir.HeaderRefs, context TypeContext) {
	for site in references.sites {
		if !site.id.ends_with(b.name) { continue }
		target := b.world.header_name(context, site.id) or { continue }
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
