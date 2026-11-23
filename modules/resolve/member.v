module resolve

import modules.ast { DeclarationKind }
import modules.hir { Reference, ReferenceKind }
import modules.vfs { FileId }

enum MemberRank as u8 {
	absent
	secondary
	primary
}

struct MemberQuery {
	module_id int
	name      string
	role      ReferenceKind
	primary   DeclarationKind
	secondary DeclarationKind
	rank      MemberRank
}

fn (q MemberQuery) priority(kind DeclarationKind) MemberRank {
	if kind == q.primary && q.rank != .secondary { return .primary }
	if kind == q.secondary && q.rank != .primary { return .secondary }
	return .absent
}

fn (q MemberQuery) inherited(world &World, root int) MemberSelection {
	members := world.facts.members
	owner := members.scopes[root].embedding or { return MemberSelection{} }
	if owner.invalid { return MemberSelection{ rank: .primary } }
	for rank in [MemberRank.primary, .secondary]! {
		if rank == .secondary && q.primary == q.secondary { break }
		query := MemberQuery{ ...q, rank: rank }
		selected := query.search(world, root, owner)
		if selected.rank != .absent { return selected }
	}
	return MemberSelection{}
}

fn (q MemberQuery) search(world &World, root int, owner &Embedding) MemberSelection {
	mut members := world.facts.members
	methods := q.priority(.method) != .absent
	failure := MemberSelection{ rank: .primary }
	scopes := members.promoted(root, methods, owner, world.control) or {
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

fn (w &World) member_definition(file FileId, receiver MemberReceiver,
	reference Reference) ?Definition {
	caller := w.scope(file)?
	query := receiver.query(caller.module, reference)?
	typ := receiver.typ
	if typ.shape.dereferenced().head() != .nominal { return none }
	promote := receiver.kind == .instance || reference.kind == .field
	return query.resolve(w, typ.nominal, promote)
}

fn (query MemberQuery) resolve(w &World, owner Nominal, promote bool) ?Definition {
	mut selected, scope := w.direct_member(owner, query)?
	if promote && selected.rank != .primary {
		inherited := query.inherited(w, scope)
		preferred := int(inherited.rank) > int(selected.rank)
		selected = if preferred { inherited } else { selected }
	}
	definition := selected.definition?
	return *definition
}

fn (w &World) select_member(scope int,
	query MemberQuery) ?MemberSelection {
	entry := w.facts.members.scopes[scope]
	file := w.slots[entry.owner.file] or { return none }
	external := query.role != .layout_field && query.module_id != file.module
	return w.scope_names(scope, file)?.select(query, external)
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
	mut selected := MemberSelection{}
	mut scope := w.member_scope(nominal.owner)?
	for {
		candidate := w.select_member(scope, query)?
		preferred := int(candidate.rank) > int(selected.rank)
		selected = if preferred { candidate } else { selected }
		owner := nominal.alias_owner() or { break }
		typ := w.alias_type(owner)?
		nominal = typ.nominal
		if typ.shape.dereferenced().head() != .nominal { break }
		scope = w.member_scope(nominal.owner)?
	}
	fields := query.role in [.field, .layout_field]
	if fields && nominal.kind != .aggregate {
		return none
	}
	return selected, scope
}
