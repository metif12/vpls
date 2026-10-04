module resolve

import modules.hir { Index, ItemId, Modifiers, Reference, ReferenceKind }
import modules.syntax { Kind }
import modules.vfs { FileId }

enum MemberKind as u8 {
	enum_value
	field
}

@[noinit]
struct Nominal {
	owner ItemId @[required]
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
	kind := match use {
		.construct { ReceiverKind.type_name }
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
	if use in [.construct, .call] {
		return MemberReceiver{r.typ, .instance}
	}
	shape := r.typ.shape.project(use)?
	return MemberReceiver{ValueType{r.typ.nominal, shape}, .instance}
}

fn (r ReceiverKind) member_kind(kind ReferenceKind) ?MemberKind {
	return match true {
		r == .instance && kind == .value { MemberKind.field }
		r != .type_name { none }
		kind == .value { MemberKind.enum_value }
		kind in [.field, .layout_field] { MemberKind.field }
		else { none }
	}
}

fn Nominal.from(definition Definition) ?Nominal {
	match definition.kind {
		.structure, .union_type, .enumeration {}
		else { return none }
	}
	return Nominal{definition.id.item}
}

fn MemberKind.owner(kind Kind) ?MemberKind {
	return match kind {
		.enum_declaration { MemberKind.enum_value }
		.struct_declaration, .union_declaration { MemberKind.field }
		else { none }
	}
}

struct MemberScope {
	owner ItemId
	kind  MemberKind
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

fn MemberIndex.new(index &Index) MemberIndex {
	mut members := MemberIndex{}
	mut parents := []MemberContext{cap: index.surface.items.len}
	for slot in 0 .. index.surface.items.len {
		context := members.collect(index, slot, mut parents)
		parents << context
	}
	for mut entry in members.scopes {
		entry.scope.index()
	}
	members.scopes.sort(a.owner < b.owner)
	return members
}

fn (mut m MemberIndex) collect(index &Index, slot int,
	mut parents []MemberContext) MemberContext {
	item := index.surface.items[slot]
	parent := parents[item.parent] or { MemberContext{} }
	if item.kind == .member_section && item.parent >= 0 {
		mut flags := parent.flags
		flags.clear(.exported)
		section := MemberContext{parent.scope, flags | item.modifiers}
		parents[item.parent] = section
		return section
	}
	if kind := MemberKind.owner(item.kind) {
		owner := MemberScope{ owner: index.ids[slot], kind: kind }
		m.scopes << owner
		return MemberContext{ scope: MemberScopeId{m.scopes.len - 1} }
	}
	scope := parent.scope or { return MemberContext{} }
	mut flags := parent.flags | item.modifiers
	if item.kind in conditional_containers {
		flags.set(.conditional)
	}
	if item.kind == .comptime_for {
		m.scopes[scope.index].scope.complete = false
	}
	if m.scopes[scope.index].kind == .enum_value {
		flags.set(.exported)
	}
	if item.kind in [.field_declaration, .enum_variant] {
		context := Context{ modifiers: flags }
		m.scopes[scope.index].scope.declare(index, slot, context)
		return MemberContext{}
	}
	if item.kind == .member_list || item.kind in containers {
		return MemberContext{parent.scope, flags}
	}
	return MemberContext{}
}

fn (m &MemberIndex) find(owner ItemId) ?MemberScope {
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
	return m.scopes[start]
}

fn (s &Scope) unique(name string, external bool) ?Definition {
	if !s.complete {
		return none
	}
	mut found := ?Definition(none)
	mut certain := true
	mut cursor := s.heads[name]
	for cursor > 0 {
		index := cursor - 1
		definition := s.definitions[index]
		visible := !external || definition.modifiers.has(.exported)
		conditional := definition.modifiers.has(.conditional)
		certain = !visible || (found == none && !conditional)
		found = if visible { definition } else { found }
		cursor = if certain { s.links[index] } else { 0 }
	}
	return if certain { found } else { none }
}

fn (w &World) member_definition(file FileId, receiver MemberReceiver,
	reference Reference) ?Definition {
	expected := receiver.kind.member_kind(reference.kind)?
	if receiver.typ.shape.dereferenced().head() != .nominal {
		return none
	}
	nominal := receiver.typ.nominal
	owner := w.files[nominal.owner.file] or { return none }
	member := owner.members.find(nominal.owner)?
	if member.kind != expected {
		return none
	}
	caller := w.files[file] or { return none }
	external := match reference.kind {
		.layout_field { false }
		else { caller.module != owner.module }
	}
	return member.scope.unique(reference.name, external)
}
