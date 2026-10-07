module resolve

import modules.hir { Body, LocalId, ReferenceId, ScopeId, ScopeOrder }

struct LocalOrder {
	id    LocalId
	name  string
	order ScopeOrder
}

struct LocalRange {
	start int
	end   int
}

@[noinit]
struct LocalScopeId {
	index int @[required]
}

struct LocalScope {
	scope  ScopeId
	parent ?LocalScopeId
	start  int
mut:
	end int
}

struct LocalIndex {
mut:
	names  map[string]LocalRange
	scopes []LocalScope
	locals []LocalId
}

fn LocalIndex.new(body &Body) LocalIndex {
	mut ordered := []LocalOrder{cap: body.locals.len}
	for id in body.declarations() {
		local := body.local(id)
		order := body.scope_order(local.scope)
		ordered << LocalOrder{id, local.name, order}
	}
	return LocalIndex.from(body, mut ordered)
}

fn LocalIndex.from(body &Body, mut ordered []LocalOrder) LocalIndex {
	ordered.sort_with_compare(fn (a &LocalOrder, b &LocalOrder) int {
		if a.name != b.name {
			return if a.name < b.name { -1 } else { 1 }
		}
		if a.order != b.order {
			return if a.order < b.order { -1 } else { 1 }
		}
		return if a.id < b.id { -1 } else { int(a.id != b.id) }
	})
	mut index := LocalIndex{ locals: []LocalId{cap: ordered.len} }
	for entry in ordered {
		index.locals << entry.id
	}
	mut parents := []LocalScopeId{}
	for slot, entry in ordered {
		index.declare(body, entry, slot, mut parents)
	}
	return index
}

fn (mut i LocalIndex) declare(body &Body, entry LocalOrder, slot int,
	mut parents []LocalScopeId) {
	local := body.local(entry.id)
	mut range := i.names[entry.name] or {
		parents.clear()
		LocalRange{i.scopes.len, i.scopes.len}
	}
	parent := i.enclosing(body, local.scope, mut parents)
	if current := parent {
		if i.scopes[current.index].scope == local.scope {
			i.scopes[current.index].end++
			return
		}
	}
	parents << LocalScopeId{i.scopes.len}
	i.scopes << LocalScope{local.scope, parent, slot, slot + 1}
	range = LocalRange{range.start, i.scopes.len}
	i.names[entry.name] = range
}

fn (i &LocalIndex) enclosing(body &Body, scope ScopeId,
	mut parents []LocalScopeId) ?LocalScopeId {
	for parents.len > 0 {
		parent := parents[parents.len - 1]
		if body.contains(i.scopes[parent.index].scope, scope) {
			return parent
		}
		parents.pop()
	}
	return none
}

fn (s LocalScope) visible(body &Body, id ReferenceId,
	locals []LocalId) ?LocalEntry {
	if !body.contains(s.scope, body.reference(id).scope) {
		return none
	}
	mut start, mut end := s.start, s.end
	for start < end {
		middle := start + (end - start) / 2
		visible := body.local(locals[middle]).precedes(id)
		start = if visible { middle + 1 } else { start }
		end = if visible { end } else { middle }
	}
	if start == s.start {
		return none
	}
	return LocalEntry{locals[start - 1], start - s.start > 1}
}
