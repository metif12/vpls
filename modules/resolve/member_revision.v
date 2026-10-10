module resolve

fn (m &MemberIndex) revise(world &World, changed []bool) MemberIndex {
	mut members := MemberIndex{
		scopes: []MemberScope{cap: m.scopes.len}
	}
	for scope in m.scopes {
		file := world.files[scope.owner.file] or { continue }
		if changed[file.module] { continue }
		members.scopes << scope
	}
	mut methods := []MethodDraft{}
	mut embeds := []EmbeddedDraft{}
	for _, file in world.files {
		if !changed[file.module] { continue }
		members.file(file.index, mut methods, mut embeds)
	}
	members.scopes.sort(a.owner < b.owner)
	if !m.same_owners(members) { return MemberIndex.new(world) }
	members.embeddings = m.embeddings.clone()
	members.refresh(world, changed)
	for method in methods {
		members.method(world, method)
	}
	members.inherit(world, embeds)
	for mut scope in members.scopes {
		file := world.files[scope.owner.file] or { continue }
		if changed[file.module] { scope.scope.index() }
	}
	return members
}

fn (m &MemberIndex) same_owners(other &MemberIndex) bool {
	if m.scopes.len != other.scopes.len { return false }
	for slot, scope in m.scopes {
		if scope.owner != other.scopes[slot].owner { return false }
	}
	return true
}

fn (mut m MemberIndex) refresh(world &World, changed []bool) {
	for slot in 0 .. m.embeddings.len {
		file := world.files[m.scopes[slot].owner.file] or { continue }
		if !changed[file.module] { continue }
		m.embeddings[slot] = Embedding{}
	}
}
