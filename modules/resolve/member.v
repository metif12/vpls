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
	scopes     []MemberScope
	embeddings []Embedding
}

struct MethodDraft {
	index &Index
	slot  int
	flags Modifiers
}

struct EmbeddedDraft {
	parent ItemId
	owner  ItemId
	flags  Modifiers
}

fn MemberIndex.new(world &World) MemberIndex {
	mut members := MemberIndex{}
	mut methods := []MethodDraft{}
	mut embeds := []EmbeddedDraft{}
	for _, file in world.files {
		members.file(file.index, mut methods, mut embeds)
	}
	members.scopes.sort(a.owner < b.owner)
	for method in methods {
		members.method(world, method)
	}
	members.inherit(world, embeds)
	for mut entry in members.scopes {
		entry.scope.index()
	}
	return members
}

fn (mut m MemberIndex) file(index &Index, mut methods []MethodDraft,
	mut embeds []EmbeddedDraft) {
	mut parents := []MemberContext{cap: index.surface.items.len}
	for slot in 0 .. index.surface.items.len {
		context := m.collect(index, slot, mut parents, mut methods, mut embeds)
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
	mut parents []MemberContext, mut methods []MethodDraft,
	mut embeds []EmbeddedDraft) MemberContext {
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
	if item.kind == .embedded_type {
		owner := m.scopes[scope.index].owner
		embeds << EmbeddedDraft{owner, index.ids[slot], flags}
		return MemberContext{}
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

@[params]
struct MemberQuery {
	module_id int       @[required]
	name      string    @[required]
	use       MemberUse @[required]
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
	reference Reference, mut search MemberSearch) ?Definition {
	use := receiver.kind.member_use(reference.kind)?
	caller := w.files[file] or { return none }
	query := MemberQuery{
		module_id: caller.module
		name:      reference.name
		use:       use
	}
	direct := w.direct_member(receiver.typ, query)?
	mut selected := direct.selection
	promote := use in [.instance_value, .instance_call, .field]
	if promote && selected.rank != .primary {
		inherited := search.select(w, direct.scope, query)
		preferred := int(inherited.rank) > int(selected.rank)
		selected = if preferred { inherited } else { selected }
	}
	definition := selected.definition?
	return *definition
}

struct DirectMember {
	selection MemberSelection
	scope     MemberScopeId
}

fn (w &World) direct_member(value ValueType, query MemberQuery) ?DirectMember {
	mut typ := value
	mut shape := typ.shape.dereferenced()
	if shape.head() != .nominal {
		return none
	}
	mut selected := MemberSelection{}
	mut scope := w.members.find(typ.nominal.owner)?
	for {
		entry := &w.members.scopes[scope.index]
		file := w.files[entry.owner.file] or { return none }
		external := query.use != .layout && query.module_id != file.module
		candidate := entry.scope.select(query.name, external, query.use)
		preferred := int(candidate.rank) > int(selected.rank)
		selected = if preferred { candidate } else { selected }
		owner := typ.nominal.alias_owner() or { break }
		typ = w.aliases.get(owner)?
		shape = typ.shape.dereferenced()
		if shape.head() != .nominal {
			break
		}
		scope = w.members.find(typ.nominal.owner)?
	}
	fields := query.use in [.field, .layout]
	if fields && typ.nominal.kind != .aggregate {
		return none
	}
	return DirectMember{selected, scope}
}
