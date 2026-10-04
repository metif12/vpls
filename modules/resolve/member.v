module resolve

import modules.ast { DeclarationKind }
import modules.hir { DefId, Index, ItemId, Modifiers, Reference }
import modules.syntax { Kind }
import modules.vfs { FileId }

enum NominalKind as u8 {
	aggregate
	alias
	enumeration
	interface_type
}

@[noinit]
struct Nominal {
	owner ItemId      @[required]
	kind  NominalKind @[required]
}

enum ReceiverKind as u8 {
	type_name
	instance
	callable
}

@[noinit]
struct MemberReceiver {
	typ  ValueType    @[required]
	kind ReceiverKind @[required]
}

fn Nominal.from(definition Definition) ?Nominal {
	kind := match definition.kind {
		.structure, .union_type { NominalKind.aggregate }
		.type_alias { NominalKind.alias }
		.enumeration { NominalKind.enumeration }
		.interface_type { NominalKind.interface_type }
		else { return none }
	}
	return Nominal{definition.id.item, kind}
}

fn (n Nominal) alias_owner() ?ItemId {
	return if n.kind == .alias { n.owner } else { none }
}

fn NominalKind.owner(kind Kind) ?NominalKind {
	return match kind {
		.enum_declaration { NominalKind.enumeration }
		.type_declaration { NominalKind.alias }
		.struct_declaration, .union_declaration { NominalKind.aggregate }
		.interface_declaration { NominalKind.interface_type }
		else { none }
	}
}

struct MemberScope {
	owner ItemId
	kind  NominalKind
mut:
	scope Scope
}

@[noinit]
struct MemberScopeId {
	index int @[required]
}

struct MemberContext {
	scope ?MemberScopeId
	flags Modifiers
}

struct MemberIndex {
mut:
	scopes []MemberScope
}

struct MethodDraft {
	index &Index
	slot  int
	flags Modifiers
}

fn MemberIndex.new(world &World) MemberIndex {
	mut members := MemberIndex{}
	mut methods := []MethodDraft{}
	for _, file in world.files {
		members.file(file.index, mut methods)
	}
	members.scopes.sort(a.owner < b.owner)
	for method in methods {
		members.method(world, method)
	}
	for mut entry in members.scopes {
		entry.scope.index()
	}
	return members
}

fn (mut m MemberIndex) file(index &Index, mut methods []MethodDraft) {
	mut parents := []MemberContext{cap: index.surface.items.len}
	for slot in 0 .. index.surface.items.len {
		context := m.collect(index, slot, mut parents, mut methods)
		parents << context
	}
}

fn (mut m MemberIndex) method(world &World, draft MethodDraft) {
	index := draft.index
	hint := index.surface.methods[draft.slot] or { return }
	owner := index.ids[draft.slot]
	context := TypeContext.from(index, owner) or { return }
	nominal := world.nominal_type(context, hint.receiver) or { return }
	caller := world.files[index.file] or { return }
	declaring := world.files[nominal.owner.file] or { return }
	if caller.module != declaring.module {
		return
	}
	scope := m.find(nominal.owner) or { return }
	mut flags := draft.flags
	if hint.kind == .parameterized {
		flags.set(.conditional)
	}
	kind := if hint.kind == .static_function {
		DeclarationKind.function
	} else {
		DeclarationKind.method
	}
	for name in index.surface.items[draft.slot].names {
		definition := Definition{DefId{owner, name}, kind, flags}
		m.scopes[scope.index].scope.definitions << definition
	}
}

fn (mut m MemberIndex) collect(index &Index, slot int,
	mut parents []MemberContext, mut methods []MethodDraft) MemberContext {
	item := index.surface.items[slot]
	parent := parents[item.parent] or { MemberContext{} }
	if item.kind == .member_section && item.parent >= 0 {
		mut flags := parent.flags
		flags.clear(.exported)
		section := MemberContext{parent.scope, flags | item.modifiers}
		parents[item.parent] = section
		return section
	}
	if kind := NominalKind.owner(item.kind) {
		owner := MemberScope{ owner: index.ids[slot], kind: kind }
		m.scopes << owner
		return MemberContext{ scope: MemberScopeId{m.scopes.len - 1} }
	}
	mut flags := parent.flags | item.modifiers
	if item.kind in conditional_containers {
		flags.set(.conditional)
	}
	if parent.scope == none && slot in index.surface.methods {
		methods << MethodDraft{index, slot, flags}
	}
	scope := parent.scope or {
		return MemberContext{ flags: flags }
	}
	if item.kind == .comptime_for {
		m.scopes[scope.index].scope.complete = false
	}
	if m.scopes[scope.index].kind in [.enumeration, .interface_type] {
		flags.set(.exported)
	}
	if item.kind in [.field_declaration, .enum_variant, .interface_method] {
		context := Context{ modifiers: flags }
		m.scopes[scope.index].scope.declare(index, slot, context)
		return MemberContext{}
	}
	if item.kind == .member_list || item.kind in containers {
		return MemberContext{parent.scope, flags}
	}
	return MemberContext{}
}

fn (m &MemberIndex) find(owner ItemId) ?MemberScopeId {
	mut start := 0
	mut end := m.scopes.len
	for start < end {
		middle := start + (end - start) / 2
		past := m.scopes[middle].owner < owner
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == m.scopes.len || m.scopes[start].owner != owner {
		return none
	}
	return MemberScopeId{start}
}

struct MemberSelection {
	definition ?&Definition
	rank       MemberRank
}

fn (s &Scope) select(name string, external bool,
	use MemberUse) MemberSelection {
	if !s.complete {
		return MemberSelection{ rank: .primary }
	}
	mut found := ?&Definition(none)
	mut best := MemberRank.absent
	mut cursor := s.heads[name]
	for cursor > 0 {
		index := cursor - 1
		cursor = s.links[index]
		definition := &s.definitions[index]
		rank := use.rank(definition.kind)
		if rank == .absent {
			continue
		}
		if best == .primary && rank == .secondary {
			continue
		}
		visible := !external || definition.modifiers.has(.exported)
		unconditional := !definition.modifiers.has(.conditional)
		unique := rank != best && visible && unconditional
		found = if unique { ?&Definition(definition) } else { none }
		best = rank
	}
	return MemberSelection{found, best}
}

fn (w &World) member_definition(file FileId, receiver MemberReceiver,
	reference Reference) ?Definition {
	use := receiver.kind.member_use(reference.kind)?
	caller := w.files[file] or { return none }
	mut typ := receiver.typ
	mut shape := typ.shape.dereferenced()
	mut selected := MemberSelection{}
	for shape.head() == .nominal {
		candidate := typ.nominal.select(w, caller.module, reference.name, use)?
		preferred := int(candidate.rank) > int(selected.rank)
		selected = if preferred { candidate } else { selected }
		owner := typ.nominal.alias_owner() or { break }
		typ = w.aliases.get(owner)?
		shape = typ.shape.dereferenced()
	}
	fields := use in [.field, .layout]
	if fields && typ.nominal.kind != .aggregate {
		return none
	}
	definition := selected.definition?
	return *definition
}

fn (n Nominal) select(world &World, module_id int,
	name string, use MemberUse) ?MemberSelection {
	member := world.members.find(n.owner)?
	owner := world.files[n.owner.file] or { return none }
	external := use != .layout && module_id != owner.module
	scope := &world.members.scopes[member.index].scope
	return scope.select(name, external, use)
}
