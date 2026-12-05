module hir

import arrays { stable_sort }
import modules.sequence { partition_point }

@[noinit]
pub struct ScopeId {
	index int @[required]
}

pub const root_scope = ScopeId{0}

@[noinit]
pub struct LocalId {
	index int @[required]
}

pub fn (a LocalId) < (b LocalId) bool {
	return a.index < b.index
}

pub fn (id LocalId) symbol(owner ItemId) SymbolId {
	return SymbolId{.local, id.index, owner}
}

@[noinit]
pub struct Ids[T] {
	end int
mut:
	next int
}

pub fn (mut i Ids[T]) next() ?T {
	if i.next == i.end {
		return none
	}
	id := T{ index: i.next }
	i.next++
	return id
}

pub enum LocalKind as u8 {
	pattern
	parameter
	receiver
	variable
	iterator
	receive
	reflection
	type_name
	type_parameter
	guard
	capture
	implicit
	contextual
}

@[noinit]
pub struct Local {
pub:
	name    string
	scope   ScopeId
	visible int
	kind    LocalKind
	mutable bool
}

fn (l Local) capture_reference() ?ReferenceId {
	if l.kind != .capture { return none }
	return ReferenceId{l.visible - 1}
}

struct SparseEntry[K, V] {
	id    K
	value V
}

@[noinit]
pub struct SparseMap[K, V] {
mut:
	entries []SparseEntry[K, V]
}

fn (mut m SparseMap[K, V]) append(id K, value V) {
	assert m.entries.len == 0 || m.entries.last().id < id
	m.entries << SparseEntry[K, V]{id, value}
}

pub fn (m &SparseMap[K, V]) get(id K) ?V {
	before := fn (entry SparseEntry[K, V], key K) bool { return entry.id < key }
	slot := partition_point(m.entries, id, before)
	entry := m.entries[slot] or { return none }
	return if entry.id == id { entry.value } else { none }
}

fn (m &SparseMap[K, V]) cost() uint {
	return uint(m.entries.cap) * sizeof(SparseEntry[K, V])
}

pub struct InputRange {
	scope ScopeId
pub:
	range Span
}

struct BodyDetails {
mut:
	scopes      LexicalScopes
	operands    []ExpectedType
	projections []ValueUse
	annotations SparseMap[ReferenceId, TypeShape]
	signatures  SparseMap[LocalId, Span]
	captures    SparseMap[LocalId, LocalId]
	evidence    []ValueInput
	operations  SparseMap[ReferenceId, Operation]
pub:
	actuals      SparseMap[ReferenceId, InputRange]
	applications SparseMap[ReferenceId, TypeArguments]
	patterns     SparseMap[ReferenceId, ReferenceUse]
	types        SparseMap[LocalId, ValueOrigin]
}

@[heap; noinit]
pub struct Body {
	BodyDetails
	names LocalNames
pub:
	locals          []Local
	references      []Reference
	local_sites     SiteRanges[LocalId]
	reference_sites SiteRanges[ReferenceId]
	owner           ItemId
	range           Span
	inputs          BodyInputs
}

fn (mut l BodyLowering) build(owner ItemId, range Span) &Body {
	locals := BodyLowering.snapshot(l.locals)
	mut body := &Body{
		locals:          locals
		BodyDetails:     l.BodyDetails
		references:      BodyLowering.snapshot(l.references)
		local_sites:     SiteRanges.from(l.local_sites)
		reference_sites: SiteRanges.from(l.reference_sites)
		owner:           owner
		range:           range
		names:           LocalNames.from(locals)
		inputs:          l.required.resolve(&l.BodyDetails)
	}
	for id in body.declarations() {
		capture := body.local(id).capture_reference() or { continue }
		bound := body.resolve(capture) or { continue }
		original := body.original(bound) or { continue }
		body.captures.append(id, original)
	}
	return body
}

pub fn (b &Body) cache_cost() uint {
	mut bytes := uint(b.locals.cap) * sizeof(Local)
	bytes += uint(b.names.cap) * sizeof(ScopedLocal)
	bytes += uint(b.inputs.words.cap) * sizeof(InputWord)
	bytes += uint(b.scopes.cap) * sizeof(LexicalScope)
	bytes += uint(b.references.cap) * sizeof(Reference)
	bytes += uint(b.operands.cap) * sizeof(ExpectedType)
	bytes += uint(b.evidence.cap) * sizeof(ValueInput)
	bytes += uint(b.projections.cap) * sizeof(ValueUse)
	bytes += b.types.cost() + b.captures.cost()
	bytes += b.signatures.cost() + b.annotations.cost()
	bytes += b.actuals.cost() + b.operations.cost()
	bytes += b.patterns.cost() + b.applications.cost()
	for entry in b.applications.entries {
		bytes += uint(entry.value.terms.cap) * sizeof(TypeArgument)
	}
	return bytes + b.local_sites.cost() + b.reference_sites.cost()
}

pub fn (b &Body) local(id LocalId) Local {
	return b.locals[id.index]
}

pub fn (b &Body) reference(id ReferenceId) Reference {
	return b.references[id.index]
}

pub fn (b &Body) contains(outer ScopeId, inner ScopeId) bool {
	if outer == root_scope { return true }
	mut scope := inner
	for scope.index > outer.index {
		scope = b.scopes[scope.index - 1].parent
	}
	return scope == outer
}

pub fn (b &Body) uses() Ids[ReferenceId] {
	return Ids[ReferenceId]{ end: b.references.len }
}

pub fn (b &Body) declarations() Ids[LocalId] {
	return Ids[LocalId]{ end: b.locals.len }
}

pub fn Body.at(bodies []&Body, id ItemId) ?&Body {
	start := partition_point(bodies, id, fn (item &Body, key ItemId) bool {
		return item.owner < key
	})
	if start == bodies.len || bodies[start].owner != id {
		return none
	}
	return bodies[start]
}

pub fn (b &Body) projections(origin ValueOrigin) []ValueUse {
	return b.projections[origin.start..origin.end]
}

pub fn (body &Body) original(id LocalId) ?LocalId {
	if body.local(id).kind == .capture { return body.captures.get(id) }
	return id
}

enum NameUse {
	lookup
	type_name
	value
}

@[noinit]
pub struct NameScope {
	body  &Body
	scope ScopeId
	at    int
	use   NameUse
}

pub fn (body &Body) names_at(id ReferenceId) NameScope {
	ref := body.reference(id)
	use := match ref.kind {
		.type_name, .signature_type { NameUse.type_name }
		.value, .write, .callee {
			if ref.unqualified() { NameUse.value } else { .lookup }
		}
		else { NameUse.lookup }
	}
	return NameScope{body, ref.scope, id.index, use}
}

pub fn (body &Body) formula(id ReferenceId) ?Formula {
	op := body.operations.get(id)?
	inputs := body.actuals.get(id)?
	return Formula{op, inputs.range}
}

pub fn (body &Body) argument_names(id ReferenceId) ?NameScope {
	inputs := body.actuals.get(id)?
	return NameScope{body, inputs.scope, id.index, .value}
}

pub fn (body &Body) resolve(id ReferenceId) ?LocalId {
	ref := body.reference(id)
	if !ref.unqualified() { return none }
	names := body.names_at(id)
	return names.binding(names.visible(ref.name)?)
}

pub fn (s NameScope) binding(first LocalEntry) ?LocalId {
	if first.duplicate { return none }
	local := s.body.local(first.id)
	if local.kind in [.type_name, .type_parameter] { return first.id }
	if s.use == .type_name { return none }
	boundary := s.body.scopes.environment(s.scope).boundary
	return if local.scope.index < boundary.index { none } else { first.id }
}

pub fn (s NameScope) visible(name &string) ?LocalEntry {
	return s.body.names.group(*name).visible(s)
}

pub fn (body &Body) definition_at(offset int) ?LocalMatch {
	site := if declaration := body.local_sites.at(offset) {
		declaration
	} else {
		reference := body.reference_sites.at(offset)?
		id := body.resolve(reference.id)?
		NameSite[LocalId]{id, reference.selection}
	}
	original := body.original(site.id)?
	if body.local(original).kind == .pattern { return none }
	local := LocalSource{body, original}
	return local.at(site.selection)
}

pub fn (s NameScope) completions(prefix string, limit int) Candidates {
	if s.use != .value || limit <= 0 { return Candidates{} }
	names := s.body.names
	start := names.lower_bound(prefix)
	mut candidates := []Candidate{cap: int_min(limit, names.len - start)}
	mut slot := start
	for slot < names.len {
		name := names[slot].local.name
		if !name.starts_with(prefix) { break }
		group := names.group_at(slot)
		slot += group.len
		entry := group.visible(s) or { continue }
		local := s.binding(entry) or { continue }
		kind := s.body.local(local).kind
		if kind in [.type_name, .type_parameter] { continue }
		if kind in [.reflection, .pattern, .contextual] { continue }
		if kind == .capture && s.body.original(local) == none { continue }
		if candidates.len == limit {
			return Candidates{candidates, true}
		}
		candidates << Candidate{ name: name, kind: .variable }
	}
	return Candidates{candidates, false}
}

pub fn (b &Body) arguments(range Span) []ValueInput {
	return b.evidence[range.start..range.end]
}

pub fn (b &Body) annotation(id ReferenceId) TypeShape {
	return b.annotations.get(id) or { nominal_shape }
}

@[noinit]
pub struct SiteRanges[T] {
	first int
	slots []int
pub:
	ordered []NameSite[T]
}

fn SiteRanges.from[T](sites []NameSite[T]) SiteRanges[T] {
	if sites.len == 0 { return SiteRanges[T]{} }
	first := sites[0].id.index
	width := sites.last().id.index - first + 1
	mut ordered := BodyLowering.snapshot(sites)
	reordered := NameSite.order(mut ordered)
	if !reordered && width == sites.len {
		return SiteRanges[T]{ first: first, ordered: ordered }
	}
	mut slots := []int{len: width, init: -1}
	for slot, site in ordered { slots[site.id.index - first] = slot }
	return SiteRanges[T]{first, slots, ordered}
}

pub fn (s &SiteRanges[T]) selection(id T) ?Span {
	index := id.index - s.first
	slot := s.slots[index] or { index }
	site := s.ordered[slot] or { return none }
	return site.selection
}

pub fn (s &SiteRanges[T]) at(offset int) ?NameSite[T] {
	return NameSite.at(s.ordered, offset)
}

fn (s &SiteRanges[T]) cost() uint {
	sites := uint(s.ordered.cap) * sizeof(NameSite[T])
	return sites + uint(s.slots.cap) * sizeof(int)
}

pub struct NameSite[T] {
pub:
	id        T    @[required]
	selection Span @[required]
}

pub fn NameSite.order[T](mut sites []NameSite[T]) bool {
	mut moves := 0
	for slot in 1 .. sites.len {
		site := sites[slot]
		mut at := slot
		for at > 0 {
			previous := sites[at - 1]
			if previous.selection.start <= site.selection.start { break }
			sites[at] = previous
			at--
		}
		if at == slot { continue }
		sites[at] = site
		moves += slot - at
		if moves < sites.len { continue }
		stable_sort(mut sites, fn (a NameSite[T], b NameSite[T]) bool {
			return a.selection.start < b.selection.start
		})
		return true
	}
	return moves > 0
}

pub fn NameSite.first_at[T](sites []NameSite[T], offset int) int {
	return partition_point(sites, offset, fn (site NameSite[T], at int) bool {
		return site.selection.end <= at
	})
}

pub fn NameSite.at[T](sites []NameSite[T], offset int) ?NameSite[T] {
	start := NameSite.first_at(sites, offset)
	site := sites[start] or { return none }
	return if offset < site.selection.start { none } else { site }
}
