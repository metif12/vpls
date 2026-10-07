module resolve

import modules.hir { LocalId, LocalSource, Span }
import modules.lexer { Identifier }

@[noinit]
pub struct LocalRename {
	lexical  Lexical
	bindings []LocalId
pub:
	name   string
	ranges Entries[Span]
}

pub fn LocalRename.new(site LocalSource) !LocalRename {
	lexical := Lexical.new(site.source)
	original := lexical.original(site.id) or {
		return error('unresolved capture')
	}
	body := site.source.body
	local := body.local(original)
	supported := match local.kind {
		.parameter, .receiver { true }
		.variable, .iterator, .receive, .guard { true }
		else { false }
	}
	if !supported {
		return error('expected an explicit local value binding')
	}
	mut selected := []LocalId{}
	for id in body.declarations() {
		target := lexical.original(id) or { continue }
		if target != original { continue }
		selected << id
	}
	declaration := site.source.selection(original) or {
		return error('missing local declaration')
	}
	empty := Entries.from([]Span{})
	rename := LocalRename{lexical, selected, local.name, empty}
	rename.unique(lexical.index)!
	ranges := rename.occurrences(declaration)!
	return LocalRename{ ...rename, ranges: Entries.from(ranges) }
}

fn (r &LocalRename) occurrences(declaration Span) ![]Span {
	l := &r.lexical
	mut ranges := [declaration]
	mut previous := declaration
	for site in l.source.references {
		resolved := l.resolve(site.id)
		use := l.source.body.reference(site.id)
		unknown := resolved == none && use.receiver == none
		if unknown && use.name == r.name {
			return error('unresolved use of the local name')
		}
		id := resolved or { continue }
		if !r.selected(id) || site.selection == previous { continue }
		if site.selection.start < previous.end {
			return error('overlapping rename occurrences')
		}
		ranges << site.selection
		previous = site.selection
	}
	return ranges
}

pub fn (r &LocalRename) check(name Identifier) ! {
	reserved := match name.name {
		'map', 'thread' { true }
		else { name.name in builtin_types }
	}
	if name.name[0] == `_` || reserved {
		return error('reserved local name')
	}
	if !name.name.is_lower() {
		return error('local names must use snake_case')
	}
	body := r.lexical.source.body
	mut ordered := []LocalOrder{cap: body.locals.len}
	for id in body.declarations() {
		local := body.local(id)
		key := if r.selected(id) { name.name } else { local.name }
		ordered << LocalOrder{id, key, body.scope_order(local.scope)}
	}
	index := LocalIndex.from(body, mut ordered)
	r.unique(index)!
	changed := Lexical{ ...r.lexical, index: index }
	for id in body.uses() {
		reference := body.reference(id)
		if reference.receiver != none { continue }
		before := r.lexical.visible(id, reference.name)
		selected := if entry := before { r.selected(entry.id) } else { false }
		key := if selected { name.name } else { reference.name }
		after := changed.visible(id, key)
		if before == after { continue }
		return error('rename would change name resolution')
	}
}

fn (r &LocalRename) unique(index LocalIndex) ! {
	for scope in index.scopes {
		if scope.end - scope.start < 2 { continue }
		locals := index.locals[scope.start..scope.end]
		if !locals.any(r.selected(it)) { continue }
		return error('rename would duplicate a local declaration')
	}
}

fn (r &LocalRename) selected(id LocalId) bool {
	mut start, mut end := 0, r.bindings.len
	for start < end {
		middle := start + (end - start) / 2
		past := r.bindings[middle] < id
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	return start < r.bindings.len && r.bindings[start] == id
}
