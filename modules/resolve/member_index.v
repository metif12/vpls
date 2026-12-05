module resolve

import modules.ast { DeclarationKind }
import modules.hir { Index, Item, ItemId }
import modules.task { Control }
import modules.sequence { partition_point }

struct NamedDefinition {
	Definition
	name string
}

struct MemberScope {
	Nominal
mut:
	names     ?&MemberNames
	embedding ?&Embedding
}

fn (s MemberScope) parents() ?[]EmbeddedScope {
	group := s.embedding or { return []EmbeddedScope{} }
	if group.invalid { return none }
	return group.edges
}

struct MemberBase {
	slot      int
	arguments ?&Substitution
}

struct MemberNames {
	base ?MemberBase
mut:
	entries  []NamedDefinition
	complete bool = true
}

fn (mut s MemberNames) append(name string, definition Definition) {
	key := definition.kind.member_name(name)
	s.entries << NamedDefinition{definition, key}
}

fn (mut names MemberNames) embedded(kind NominalKind, index &Index, slot int) {
	item := index.surface.items[slot]
	if kind != .aggregate || item.names.len != 1 { return }
	id := index.declaration(index.id(slot), 0) or { return }
	decl := Definition{id, .field, item.modifiers | .exported}
	names.append(item.names[0], decl)
}

fn (mut names MemberNames) method(world &World, owner ItemId, receiver ItemId) {
	caller := world.scope(owner.file) or { return }
	index := caller.index
	item := index.item(owner) or { return }
	hint := item.method or { return }
	context := TypeContext.from(index, owner) or { return }
	receiver_type := hint.receiver.TypeName
	declared_type := world.type_name(context, receiver_type)
	if declared_type !is Definition { return }
	if declared_type.id.owner != receiver { return }
	mut flags := item.modifiers
	if hint.kind == .parameterized {
		flags.set(.parameterized)
	}
	kind := if hint.kind == .static_function {
		DeclarationKind.function
	} else {
		DeclarationKind.method
	}
	for ordinal, name in item.names {
		id := index.declaration(owner, ordinal) or { continue }
		names.append(name, Definition{id, kind, flags})
	}
}

fn (s &MemberNames) lower_bound(name string) int {
	before := fn (row NamedDefinition, key string) bool {
		return row.name < key
	}
	return partition_point(s.entries, name, before)
}

fn (s &MemberNames) contains(name string) bool {
	entry := s.entries[s.lower_bound(name)] or { return false }
	return entry.name == name
}

fn (s &MemberNames) collect(prefixes [2]string, mut keys []string) {
	for prefix in prefixes {
		for i in s.lower_bound(prefix) .. s.entries.len {
			name := s.entries[i].name
			if !name.starts_with(prefix) { break }
			keys << name
		}
		if prefix == '' { break }
	}
}

fn (w &World) container_methods() ?&MemberNames {
	mut members := w.facts.members
	if cached := members.containers { return cached }
	mut names := &MemberNames{}
	for slot in 0 .. w.ids.len {
		if w.control.checkpoint(0) { return none }
		index := w.inputs.index(slot)
		names.include_containers(index, w.control)?
	}
	names.entries.sort(a.name < b.name)
	members.containers = names
	return names
}

fn (mut s MemberNames) include_containers(index &Index, control Control) ? {
	for i, slot in index.surface.container_methods {
		if control.checkpoint(i) { return none }
		item := &index.surface.items[slot]
		for ordinal, name in item.names {
			symbol := index.declaration(index.id(slot), ordinal) or { continue }
			s.append(name, Definition{symbol, .method, item.modifiers})
		}
	}
}

fn (s &MemberNames) select[T](query &T, w &World) MemberSelection {
	restricted := query.access !in [.contract, .layout]
	if !s.complete { return uncertain_member }
	mut selected := MemberSelection{}
	start := s.lower_bound(query.name)
	for slot in start .. s.entries.len {
		entry := &s.entries[slot]
		if entry.name != query.name { break }
		if query.kind != entry.kind { continue }
		if w.control.checkpoint(slot) { return uncertain_member }
		fit := query.bind(w, entry) or { continue }
		private := restricted && !entry.modifiers.has(.exported)
		owner := entry.id.owner.file
		visible := !private || w.slots[owner].module == query.module_id
		active := !entry.modifiers.has(.conditional) && fit.rank != .unknown
		member := BoundDefinition{entry.Definition, fit.bindings}
		found := if visible && active { ?BoundDefinition(member) } else { none }
		selected = selected.merge(MemberSelection{fit.rank, found})
	}
	return selected
}

@[heap]
struct MemberIndex {
mut:
	scopes     []MemberScope
	slots      map[&Item]int
	plans      [3]MemberPlan
	containers ?&MemberNames
}

fn (mut m MemberIndex) validate_embeddings(first int) {
	count := m.scopes.len - first
	mut order := EmbeddingOrder{
		parents: [][]int{len: count}
		pending: []int{len: count}
	}
	for slot in 0 .. count {
		order.include(m, first, slot)
	}
	for order.ready.len > 0 {
		leaf := order.ready.pop()
		order.release(leaf)
	}
	for slot, pending in order.pending {
		if pending == 0 { continue }
		mut group := m.scopes[first + slot].embedding or { continue }
		group.invalid = true
	}
}

enum Promotion {
	fields
	methods
	names
}

fn (mut m MemberIndex) promoted(root int, mode Promotion,
	control Control) ?[]int {
	plan := m.plans[int(mode)]
	if plan.root == root { return plan.slots }
	edges := m.scopes[root].parents()?
	if edges.len == 0 { return []int{} }
	interfaces := mode != .fields || m.scopes[root].kind == .interface_type
	mut seen := []MemberVisit{len: m.scopes.len}
	mut pending := edges.clone()
	mut slots := []int{}
	for step := 0; pending.len > 0; step++ {
		if control.checkpoint(step) { return none }
		edge := pending.pop()
		if seen[edge.source].has(.selected) { continue }
		seen[edge.source].set(.selected)
		target := &m.scopes[edge.target]
		if target.kind == .interface_type && !interfaces { continue }
		slots << edge.source
		source := &m.scopes[edge.source]
		if mode == .methods && source.kind == .alias { continue }
		if seen[edge.target].has(.expanded) { continue }
		seen[edge.target].set(.expanded)
		if group := target.embedding { pending << group.edges }
	}
	m.plans[int(mode)] = MemberPlan{root, slots}
	return slots
}

struct EmbeddingOrder {
mut:
	parents [][]int
	pending []int
	ready   []int
}

fn (mut order EmbeddingOrder) include(members &MemberIndex, first int, slot int) {
	scope := members.scopes[first + slot].embedding or { return }
	if scope.invalid { return }
	for edge in scope.edges {
		child := members.scopes[edge.target].embedding or { continue }
		if edge.target < first {
			order.pending[slot] += int(child.invalid)
			continue
		}
		order.pending[slot]++
		order.parents[edge.target - first] << slot
	}
	if order.pending[slot] == 0 { order.ready << slot }
}

fn (mut order EmbeddingOrder) release(leaf int) {
	for parent in order.parents[leaf] {
		order.pending[parent]--
		if order.pending[parent] == 0 { order.ready << parent }
	}
}

fn (w &World) member_scope(owner ItemId) ?int {
	mut members := w.facts.members
	first := members.scopes.len
	root := w.register_scope(owner)?
	if root < first { return root }
	mut linked := false
	for current := first; current < members.scopes.len; current++ {
		if w.control.checkpoint(current) { break }
		group := w.embedding_group(members.scopes[current]) or { continue }
		members.scopes[current].embedding = group
		linked = true
	}
	if linked { members.validate_embeddings(first) }
	if !w.control.checkpoint(0) { return root }
	for i in first .. members.scopes.len {
		added := members.scopes[i].owner
		source := w.scope(added.file)?
		key := source.index.item(added)?
		members.slots.delete(key)
	}
	members.scopes.trim(first)
	return none
}

fn (w &World) register_scope(owner ItemId) ?int {
	file := w.scope(owner.file)?
	item := file.index.item(owner)?
	mut members := w.facts.members
	if slot := members.slots[item] { return slot }
	kind := NominalKind.owner(item.kind)?
	slot := members.scopes.len
	members.scopes << MemberScope{ Nominal: Nominal{owner, kind} }
	members.slots[item] = slot
	return slot
}

fn (w &World) scope_names(slot int) ?&MemberNames {
	mut members := w.facts.members
	scope := members.scopes[slot]
	if names := scope.names { return names }
	file := w.scope(scope.owner.file)?
	index := file.index
	owner := index.slot(scope.owner)?
	receiver := &index.surface.items[owner]
	base := file.base_scope(scope.Nominal)
	mut names := &MemberNames{ base: base }
	for i in index.children(owner, w.control) {
		item := &index.surface.items[i]
		if NominalKind.owner(item.kind) != none { continue }
		if item.kind == .embedded_type {
			names.embedded(scope.kind, index, i)
			continue
		}
		Definition.collect(mut names, index, i)
	}
	for i, method in w.symbols(file.module)?.receiver_methods(receiver) {
		if w.control.checkpoint(i) { return none }
		names.method(w, method, scope.owner)
	}
	if w.control.checkpoint(0) { return none }
	names.entries.sort(a.name < b.name)
	members.scopes[slot].names = names
	return names
}

fn (s FileScope) base_scope(nominal Nominal) ?MemberBase {
	w := s.world
	typ := w.alias_type(nominal.alias_owner()?)?
	base := s.member_owner(typ, true)?
	return MemberBase{w.member_scope(base.owner)?, typ.arguments}
}

@[flag]
enum MemberVisit as u8 {
	selected
	expanded
}

struct MemberPlan {
	root  int = -1
	slots []int
}

struct EmbeddedScope {
	source int
	target int
}

struct Embedding {
mut:
	edges   []EmbeddedScope
	invalid bool
}

fn (w &World) embedding_group(scope MemberScope) ?&Embedding {
	file := w.scope(scope.owner.file)?
	index := file.index
	parent := index.slot(scope.owner)?
	mut edges := []EmbeddedScope{}
	for i in index.children(parent, w.control) {
		item := &index.surface.items[i]
		if item.kind != .embedded_type { continue }
		if item.names.len != 1 || item.modifiers.has(.conditional) {
			return &Embedding{ invalid: true }
		}
		edge := w.embedding(index.id(i), scope.kind) or {
			return &Embedding{ invalid: true }
		}
		edges << edge
	}
	if edges.len == 0 { return none }
	return &Embedding{ edges: edges }
}

fn (world &World) embedding(owner ItemId, parent NominalKind) ?EmbeddedScope {
	mut typ := world.value_type(owner, none)?
	mut nominal := typ.nominal()?
	source := world.register_scope(nominal.owner)?
	direct_interface := nominal.kind == .interface_type
	if parent == .interface_type {
		valid := direct_interface && typ.shape.head() == .nominal
		return if valid { EmbeddedScope{source, source} } else { none }
	}
	if parent != .aggregate {
		return none
	}
	mut shape := typ.shape.dereferenced()
	for shape.head() == .nominal {
		alias := nominal.alias_owner() or { break }
		typ = world.alias_type(alias)?
		nominal = typ.nominal()?
		shape = typ.shape.dereferenced()
	}
	supported := nominal.kind == .aggregate || direct_interface
	if !supported || shape.head() != .nominal {
		return none
	}
	return EmbeddedScope{source, world.register_scope(nominal.owner)?}
}
