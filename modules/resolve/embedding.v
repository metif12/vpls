module resolve

import modules.hir { DefId, ItemId }

struct EmbeddedScope {
	source MemberScopeId
	target MemberScopeId
}

struct Embedding {
mut:
	edges    []EmbeddedScope
	complete bool = true
}

fn (mut m MemberIndex) inherit(world &World, drafts []EmbeddedDraft) {
	if drafts.len == 0 {
		return
	}
	if m.embeddings.len == 0 {
		m.embeddings = []Embedding{len: m.scopes.len}
	}
	for draft in drafts {
		m.embed(world, draft)
	}
	m.validate_embeddings()
}

fn (mut m MemberIndex) embed(world &World, draft EmbeddedDraft) {
	parent := m.find(draft.parent) or { return }
	file := world.files[draft.owner.file] or { return }
	item := file.index.item(draft.owner) or { return }
	if item.names.len != 1 {
		m.embeddings[parent.index].complete = false
		return
	}
	kind := m.scopes[parent.index].kind
	if kind == .aggregate {
		name := item.names[0]
		id := DefId{draft.owner, name}
		flags := draft.flags | .exported
		definition := Definition{id, .field, flags}
		m.scopes[parent.index].scope.definitions << definition
	}
	edge := m.embedding(world, draft.owner, kind) or {
		m.embeddings[parent.index].complete = false
		return
	}
	if draft.flags.has(.conditional) {
		m.embeddings[parent.index].complete = false
		return
	}
	m.embeddings[parent.index].edges << edge
}

fn (m &MemberIndex) embedding(world &World, owner ItemId,
	parent NominalKind) ?EmbeddedScope {
	file := world.files[owner.file] or { return none }
	mut typ := file.types.get(owner)?
	source := m.find(typ.nominal.owner)?
	direct_interface := typ.nominal.kind == .interface_type
	if parent == .interface_type {
		valid := direct_interface && typ.shape.head() == .nominal
		return if valid { EmbeddedScope{source, source} } else { none }
	}
	if parent != .aggregate {
		return none
	}
	mut shape := typ.shape.dereferenced()
	for shape.head() == .nominal {
		alias := typ.nominal.alias_owner() or { break }
		typ = world.aliases.get(alias)?
		shape = typ.shape.dereferenced()
	}
	supported := typ.nominal.kind == .aggregate || direct_interface
	if !supported || shape.head() != .nominal {
		return none
	}
	return EmbeddedScope{source, m.find(typ.nominal.owner)?}
}

enum EmbeddingState as u8 {
	unseen
	active
	complete
}

struct EmbeddingFrame {
	scope int
mut:
	next int
}

fn (mut m MemberIndex) validate_embeddings() {
	mut states := []EmbeddingState{len: m.scopes.len}
	mut path := []EmbeddingFrame{}
	for root in 0 .. m.scopes.len {
		m.validate_embedding(root, mut states, mut path)
	}
}

fn (mut m MemberIndex) validate_embedding(root int,
	mut states []EmbeddingState, mut path []EmbeddingFrame) {
	if states[root] != .unseen {
		return
	}
	path << EmbeddingFrame{ scope: root }
	for path.len > 0 {
		m.visit_embedding(mut states, mut path)
	}
}

fn (mut m MemberIndex) visit_embedding(mut states []EmbeddingState,
	mut path []EmbeddingFrame) {
	mut frame := path.pop()
	states[frame.scope] = .active
	edges := m.embeddings[frame.scope].edges
	if frame.next == edges.len {
		states[frame.scope] = .complete
		return
	}
	target := edges[frame.next].target.index
	if states[target] == .unseen {
		path << frame
		path << EmbeddingFrame{ scope: target }
		return
	}
	valid := states[target] == .complete
	if !valid || !m.embeddings[target].complete {
		m.embeddings[frame.scope].complete = false
	}
	frame.next++
	path << frame
}

struct MemberSearch {
mut:
	pending []EmbeddedScope
	visits  []MemberVisit
	epoch   u32
}

struct MemberVisit {
mut:
	selected u32
	expanded u32
}

fn (mut s MemberSearch) select(world &World, root MemberScopeId,
	query MemberQuery) MemberSelection {
	priority := query.use.promotion()
	primary := MemberQuery{ ...query, use: priority.primary }
	selected := s.search(world, root, primary)
	if selected.rank != .absent || priority.primary == priority.secondary {
		return selected
	}
	secondary := MemberQuery{ ...query, use: priority.secondary }
	return s.search(world, root, secondary)
}

fn (mut s MemberSearch) search(world &World, root MemberScopeId,
	query MemberQuery) MemberSelection {
	if world.members.embeddings.len == 0 {
		return MemberSelection{}
	}
	owner := &world.members.embeddings[root.index]
	if !owner.complete {
		return MemberSelection{ rank: .primary }
	}
	if owner.edges.len == 0 {
		return MemberSelection{}
	}
	if s.visits.len == 0 || s.epoch == max_u32 {
		s.visits = []MemberVisit{len: world.members.scopes.len}
		s.epoch = 0
	}
	s.epoch++
	s.pending.clear()
	s.pending << owner.edges
	parent := world.members.scopes[root.index].kind
	mut selected := MemberSelection{}
	for s.pending.len > 0 {
		edge := s.pending.pop()
		candidate := s.visit(world, edge, parent, query)
		selected = selected.merge(candidate)
	}
	return selected
}

fn (mut s MemberSearch) visit(world &World, edge EmbeddedScope,
	parent NominalKind, query MemberQuery) MemberSelection {
	if s.visits[edge.source.index].selected == s.epoch {
		return MemberSelection{}
	}
	s.visits[edge.source.index].selected = s.epoch
	entry := &world.members.scopes[edge.source.index]
	kind := world.members.scopes[edge.target.index].kind
	access := query.use.embedded(parent, kind) or { return MemberSelection{} }
	lookup := MemberQuery{ ...query, use: access }
	methods := access in [.method_value, .method_call]
	if entry.kind == .alias && methods {
		return world.select_member(edge.source, lookup) or {
			MemberSelection{ rank: .primary }
		}
	}
	nominal := Nominal{entry.owner, entry.kind}
	typ := ValueType{nominal, hir.nominal_shape}
	found := world.direct_member(typ, lookup) or {
		return MemberSelection{ rank: .primary }
	}
	if s.visits[edge.target.index].expanded != s.epoch {
		s.visits[edge.target.index].expanded = s.epoch
		s.pending << world.members.embeddings[edge.target.index].edges
	}
	return found.selection
}
