module resolve

import modules.ast { DeclarationKind }
import modules.hir { Candidate, Candidates, CandidateKind, ReferenceKind }

enum MemberRank as u8 {
	absent
	secondary
	primary
}

struct BoundDefinition {
	Definition
	arguments ?&Substitution
}

struct MemberSelection {
	rank   MemberRank
	fit    TypeMatch
	member ?BoundDefinition
}

fn (a MemberSelection) merge(b MemberSelection) MemberSelection {
	if a.rank != b.rank { return if int(a.rank) > int(b.rank) { a } else { b } }
	if a.fit != b.fit { return if int(a.fit) > int(b.fit) { a } else { b } }
	left := a.member or { return a }
	right := b.member or { return b }
	if left.id == right.id { return a }
	return MemberSelection{ rank: a.rank, fit: a.fit }
}

enum MemberAccess as u8 {
	selector
	initializer
	layout
	contract
}

struct MemberUse {
	access    MemberAccess
	primary   DeclarationKind
	secondary DeclarationKind
}

fn MemberUse.from(role ReferenceKind, owner NominalKind, instance bool) ?MemberUse {
	field := DeclarationKind.field
	value := match true {
		instance { field }
		owner == .sum_type { DeclarationKind.variant }
		else { DeclarationKind.enum_member }
	}
	call := if instance { DeclarationKind.method } else { .function }
	if role == .implicit_member && owner != .enumeration { return none }
	if role == .type_name && value != .variant { return none }
	if instance && role in [.field, .layout_field] { return none }
	return match role {
		.value, .write { MemberUse{.selector, value, call} }
		.callee { MemberUse{.selector, call, value} }
		.type_name, .implicit_member { MemberUse{.selector, value, value} }
		.field { MemberUse{.initializer, field, field} }
		.layout_field { MemberUse{.layout, field, field} }
		else { none }
	}
}

struct MemberQuery {
	MemberUse
	module_id int
	name      string
	rank      MemberRank
	arguments ?&Substitution
}

fn (q MemberQuery) priority(kind DeclarationKind) MemberRank {
	if kind == q.primary && q.rank != .secondary { return .primary }
	if kind == q.secondary && q.rank != .primary { return .secondary }
	return .absent
}

fn (q MemberQuery) inherited(world &World, root int) MemberSelection {
	members := world.facts.members
	if members.scopes[root].embedding == none { return MemberSelection{} }
	for rank in [MemberRank.primary, .secondary]! {
		if rank == .secondary && q.primary == q.secondary { break }
		query := MemberQuery{ ...q, rank: rank, arguments: none }
		selected := query.search(world, root)
		if selected.rank != .absent { return selected }
	}
	return MemberSelection{}
}

fn (q MemberQuery) search(world &World, root int) MemberSelection {
	mut members := world.facts.members
	methods := q.priority(.method) != .absent
	failure := MemberSelection{ rank: .primary }
	scopes := members.promoted(root, methods, world.control) or {
		return failure
	}
	mut selected := MemberSelection{}
	for i, slot in scopes {
		if world.control.checkpoint(i) { return failure }
		found := q.candidate(world, slot, methods) or { return failure }
		selected = selected.merge(found)
	}
	return selected
}

fn (q MemberQuery) candidate(world &World, slot int, methods bool) ?MemberSelection {
	entry := world.facts.members.scopes[slot]
	if methods && entry.kind == .alias { return world.select_member(slot, q) }
	found, _ := world.direct_member(entry.Nominal, q)?
	return found
}

@[noinit]
pub struct MemberLookup {
	world   &World
	owner   Nominal
	base    MemberQuery
	promote bool
}

fn MemberLookup.from(r MemberReceiver, w &World,
	caller int, role ReferenceKind) ?MemberLookup {
	mut typ := match r {
		ValueType { r }
		TypeReceiver { r.ValueType }
		else { return none }
	}
	if typ.shape.dereferenced().head() != .nominal { return none }
	head := typ.head
	if head is TypeParameter { typ = w.bound(head)? }
	owner := typ.nominal()?
	instance := r is ValueType
	use := MemberUse.from(role, owner.kind, instance)?
	base := MemberQuery{use, caller, '', .absent, typ.arguments}
	return MemberLookup{w, owner, base, instance || role == .field}
}

pub fn (w &World) member_at(source &hir.Region, offset int) ?MemberLookup {
	w.source_scope(source)?
	point := hir.Span{offset, offset}
	body := source.enclosing(point)?
	site := body.reference_sites.at(offset)?
	context := TypeContext.from(source.index, body.owner)
	mut binder := BodyBinder{
		world:     w
		body:      body
		context:   context
		receivers: []?MemberReceiver{len: body.inputs, init: none}
	}
	for id in body.uses() {
		if w.control.checkpoint(id.index) { return none }
		if id == site.id { return binder.member(id, body.reference(id)) }
		if body.reference(id).input == 0 { continue }
		binder.target(id) or { continue }
	}
	return none
}

fn (m MemberLookup) named(name string) ?BoundDefinition {
	w := m.world
	query := MemberQuery{ ...m.base, name: name }
	mut selected, scope := w.direct_member(m.owner, query)?
	if m.promote && selected.rank != .primary {
		inherited := query.inherited(w, scope)
		preferred := int(inherited.rank) > int(selected.rank)
		selected = if preferred { inherited } else { selected }
	}
	return selected.member
}

pub fn (m &MemberLookup) candidates(prefix string, limit int) ?Candidates {
	w := m.world
	slot := w.member_scope(m.owner.owner)?
	file := w.slots[m.owner.owner.file] or { return none }
	names := w.scope_names(slot, file)?
	start := names.lower_bound(prefix)
	mut items := []Candidate{}
	mut previous := ''
	for i in start .. names.entries.len {
		if w.control.checkpoint(i) { return none }
		name := names.entries[i].name
		if !name.starts_with(prefix) { break }
		if name == previous { continue }
		previous = name
		found := m.named(name) or { continue }
		if items.len == limit { return Candidates{items, true} }
		items << found.candidate(name)
	}
	return Candidates{items, false}
}

fn (d Definition) candidate(name string) Candidate {
	kind := match d.kind {
		.method { CandidateKind.method }
		.enum_member, .variant { CandidateKind.enum_member }
		.function { CandidateKind.function }
		else { CandidateKind.field }
	}
	return Candidate{name, kind}
}

fn (w &World) select_member(scope int,
	query MemberQuery) ?MemberSelection {
	entry := w.facts.members.scopes[scope]
	file := w.slots[entry.owner.file] or { return none }
	restricted := query.access in [.selector, .initializer]
	external := restricted && query.module_id != file.module
	return w.scope_names(scope, file)?.select(query, external, w)
}

fn (w &World) scope_names(slot int, file FileSlot) ?&MemberNames {
	mut entry := &w.facts.members.scopes[slot]
	if names := entry.names { return names }
	names := w.member_names(*entry, file)?
	entry.names = names
	return names
}

fn (w &World) direct_member(receiver Nominal, query MemberQuery) ?(MemberSelection, int) {
	mut nominal := receiver
	mut active := query
	mut selected := MemberSelection{}
	mut scope := w.member_scope(nominal.owner)?
	for {
		candidate := w.select_member(scope, active)?
		preferred := int(candidate.rank) > int(selected.rank)
		selected = if preferred { candidate } else { selected }
		owner := nominal.alias_owner() or { break }
		typ := w.alias_type(owner)?
		nominal = typ.nominal()?
		if typ.shape.dereferenced().head() != .nominal { break }
		scope = w.member_scope(nominal.owner)?
		active = MemberQuery{ ...query, arguments: typ.arguments }
	}
	fields := query.access in [.initializer, .layout]
	if fields && nominal.kind != .aggregate {
		return none
	}
	return selected, scope
}
