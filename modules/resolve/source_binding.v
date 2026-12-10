module resolve

import modules.ast { DeclarationKind }
import modules.hir {
	Body,
	Region,
	Occurrence,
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

fn (c TypeContext) parameter_names(prefix string, mut keys []string) {
	mut slot := c.nearest
	for slot >= 0 {
		item := c.index.surface.items[slot]
		slot = item.parent
		params := item.parameters or { break }
		for name in params.names {
			if name.starts_with(prefix) { keys << name }
		}
	}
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

pub fn (s BindingSites) symbol_at(offset int) ?NameSite[SymbolId] {
	site := NameSite.at(s.values, offset)?
	return NameSite[SymbolId]{site.id.symbol, site.selection}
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

struct TypedLocal {
	kind hir.LocalKind
	typ  ValueType
}

@[noinit]
pub struct BindingFacts {
	declarations &DeclarationKey
	inferred     []NameSite[TypedLocal]
pub:
	names     BindingSites
	dependent []MemberSite
	semantics &Region @[required]
}

pub fn (b BindingFacts) occurrences(symbol SymbolId, mut uses []Occurrence) {
	file := b.semantics.index.file
	for site in b.names.values {
		if site.id.symbol != symbol { continue }
		uses << Occurrence{file, site.selection, site.id.kind}
	}
}

pub fn (b BindingFacts) cache_cost() uint {
	names := uint(b.names.values.cap) * sizeof(NameSite[SymbolReference])
	types := uint(b.inferred.cap) * sizeof(NameSite[TypedLocal])
	members := uint(b.dependent.cap) * sizeof(MemberSite)
	return names + types + members
}

pub fn (b BindingFacts) in_world(world &World) ?SourceBindings {
	if voidptr(b.declarations) != voidptr(world.facts.declarations) {
		return none
	}
	world.source_scope(b.semantics)?
	return SourceBindings{b, world}
}

pub fn (b BindingFacts) local_at(offset int) ?LocalMatch {
	site := b.names.symbol_at(offset)?
	local := b.semantics.local(site.id)?
	if local.source.local(local.id).kind == .pattern { return none }
	return local.at(site.selection)
}

@[noinit]
pub struct SourceBindings {
	BindingFacts
	world &World
}

pub fn (b &SourceBindings) definition_at(offset int) ?DefinitionLink {
	site := b.names.symbol_at(offset)?
	target := b.world.source_target(b.semantics, site.id)?
	return DefinitionLink{site.selection, target}
}

pub fn (b &SourceBindings) local_type(target DefinitionTarget) ?DefinitionTarget {
	if b.world.control.checkpoint(0) { return none }
	symbol := target.symbol
	source := b.semantics
	local := source.local(symbol)?
	kind := local.source.local(local.id).kind
	if kind in [.type_name, .type_parameter] { return target }
	site := NameSite.at(b.inferred, target.selection.start)?
	return b.world.definition(site.id.typ.head.symbol()?)
}

pub fn (b &SourceBindings) local_label(target DefinitionTarget) ?string {
	local := b.semantics.local(target.symbol)?
	if local.has_explicit_type() { return none }
	site := NameSite.at(b.inferred, target.selection.start)?
	mut labels := b.world.type_labels(b.semantics.index.file)?
	return labels.format(site.id.typ)
}

pub struct NameQuery {
pub:
	source &Region @[required]
	name   string
}

pub fn (q NameQuery) candidates(world &World) !BindingFacts {
	mut scratch := BindingBuffer{}
	return q.bind(world, mut scratch)
}

fn (q NameQuery) bind(world &World,
	mut scratch BindingBuffer) !BindingFacts {
	source := q.source
	control := world.control
	file := world.source_scope(source) or {
		return error('body source belongs to a different world snapshot')
	}
	start, end := source.slots()
	mut count := end - start
	if q.name == '' {
		for body in source.bodies {
			count += body.locals.len + body.references.len
		}
	}
	mut binder := SourceBinder{
		buffer:    &scratch
		FileScope: file
		source:    source
		name:      q.name
		sites:     []hir.NameSite[hir.SymbolReference]{cap: count}
	}
	mut first, mut limit := 0, 0
	for slot in start .. end {
		control.poll(0)!
		range := source.index.surface.origins[slot].range
		if q.name == '' && range.start >= limit {
			NameSite.order(mut binder.sites[first..])
			first = binder.sites.len
			limit = range.end
		}
		binder.collect(slot)
		binder.declare(slot)
	}
	control.poll(0)!
	if q.name == '' {
		NameSite.order(mut binder.sites[first..])
		deduplicate(mut binder.sites)
		NameSite.order(mut binder.inferred)
		NameSite.order(mut binder.dependent)
	}
	return BindingFacts{
		declarations: world.facts.declarations
		semantics:    source
		names:        BindingSites{binder.sites}
		dependent:    binder.dependent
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
	receivers ReceiverSlots
}

pub fn (mut buffer BindingBuffer) bind(world &World,
	source &Region) !SourceBindings {
	query := NameQuery{ source: source }
	return SourceBindings{query.bind(world, mut buffer)!, world}
}

struct SourceBinder {
	FileScope
	buffer &BindingBuffer
	name   string
	source &Region
mut:
	inferred  []NameSite[TypedLocal]
	dependent []MemberSite
	body      int
	fragment  int
	sites     []hir.NameSite[hir.SymbolReference]
}

fn (mut buffer BindingBuffer) binder(file FileScope, body &Body,
	context ?TypeContext) BodyBinder {
	count := body.inputs.len
	if count > buffer.receivers.len {
		buffer.receivers = ReceiverSlots{ len: count }
	} else {
		for i in 0 .. count { buffer.receivers[i].value = none }
	}
	return BodyBinder{file, body, context, buffer.receivers, none}
}

fn (mut b SourceBinder) collect(slot int) {
	owner := b.index.id(slot)
	bodies := b.source.bodies
	has_body := b.body < bodies.len && bodies[b.body].owner == owner
	fragments := b.source.fragments
	types := b.fragment < fragments.len && fragments[b.fragment].owner == owner
	item := &b.index.surface.items[slot]
	parameters := item.parameters
	count := if names := parameters { names.names.len } else { 0 }
	if !has_body && !types && count == 0 {
		return
	}
	context := TypeContext.from(b.index, owner)
	if has_body {
		active := bodies[b.body]
		binder := b.buffer.binder(b.FileScope, active, context)
		b.body++
		binder.references(item.is_template(), mut b)
		if b.name == '' { binder.locals(mut b) }
	}
	b.types(owner, context)
	if context == none || b.name != '' { return }
	for ordinal in 0 .. count {
		symbol := b.index.parameter(owner, ordinal) or { continue }
		target := b.world.definition(symbol) or { continue }
		b.sites << target.binding(target.selection, b.index.file)
	}
}

fn (mut b SourceBinder) declare(slot int) {
	index := b.index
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
		b.sites << target.binding(site.selection, b.index.file)
	}
}

fn (w &World) source_scope(source &Region) ?FileScope {
	file := w.scope(source.index.file) or { return none }
	if voidptr(file.index) != voidptr(source.index) {
		return none
	}
	return file
}
