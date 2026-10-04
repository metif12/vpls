module resolve

import modules.ast { DeclarationKind }
import modules.hir { DefId, Index, ItemId, Modifiers, Reference }
import modules.syntax { Kind }
import modules.vfs { FileId }

enum NominalKind as u8 {
	aggregate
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
struct ValueType {
	nominal Nominal       @[required]
	shape   hir.TypeShape @[required]
}

@[noinit]
struct MemberReceiver {
	typ  ValueType    @[required]
	kind ReceiverKind @[required]
}

fn (r MemberReceiver) project(use hir.ValueUse) ?MemberReceiver {
	construction := use == .construct && r.typ.shape.head() == .nominal
	if construction && r.typ.nominal.kind != .aggregate {
		return none
	}
	kind := match use {
		.construct, .typed { ReceiverKind.type_name }
		.call { ReceiverKind.callable }
		.application, .specialize { r.kind }
		else { ReceiverKind.instance }
	}
	if r.kind != kind {
		return none
	}
	if use == .specialize {
		return if kind == .instance { none } else { r }
	}
	if use == .application && kind != .instance {
		return r
	}
	if use in [.construct, .typed, .call] {
		return MemberReceiver{r.typ, .instance}
	}
	shape := r.typ.shape.project(use)?
	return MemberReceiver{ValueType{r.typ.nominal, shape}, .instance}
}

fn Nominal.from(definition Definition) ?Nominal {
	kind := match definition.kind {
		.structure, .union_type { NominalKind.aggregate }
		.enumeration { NominalKind.enumeration }
		.interface_type { NominalKind.interface_type }
		else { return none }
	}
	return Nominal{definition.id.item, kind}
}

fn NominalKind.owner(kind Kind) ?NominalKind {
	return match kind {
		.enum_declaration { NominalKind.enumeration }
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

fn (s &Scope) unique(name string, external bool, use MemberUse) ?Definition {
	if !s.complete {
		return none
	}
	mut found := ?Definition(none)
	mut best := MemberRank.absent
	mut certain := false
	mut cursor := s.heads[name]
	for cursor > 0 {
		index := cursor - 1
		cursor = s.links[index]
		definition := s.definitions[index]
		rank := use.rank(definition.kind)
		if rank == .absent {
			continue
		}
		if best == .primary && rank == .secondary {
			continue
		}
		visible := !external || definition.modifiers.has(.exported)
		unconditional := !definition.modifiers.has(.conditional)
		certain = rank != best && visible && unconditional
		best = rank
		found = definition
	}
	return if certain { found } else { none }
}

fn (w &World) member_definition(file FileId, receiver MemberReceiver,
	reference Reference) ?Definition {
	use := receiver.kind.member_use(reference.kind)?
	if receiver.typ.shape.dereferenced().head() != .nominal {
		return none
	}
	nominal := receiver.typ.nominal
	fields := use in [.field, .layout]
	if fields && nominal.kind != .aggregate {
		return none
	}
	owner := w.files[nominal.owner.file] or { return none }
	member := w.members.find(nominal.owner)?
	caller := w.files[file] or { return none }
	external := use != .layout && caller.module != owner.module
	scope := &w.members.scopes[member.index].scope
	return scope.unique(reference.name, external, use)
}
