module resolve

import modules.hir { BodySource, LocalId, NameSite, ReferenceId }

struct LocalEntry {
	id       LocalId
	previous int
}

struct CaptureTarget {
	id     LocalId
	target LocalId
}

@[noinit]
pub struct Lexical {
mut:
	heads    map[string]int
	entries  []LocalEntry
	captures []CaptureTarget
pub:
	source BodySource
}

pub fn Lexical.new(source BodySource) Lexical {
	mut lexical := Lexical{
		source:  source
		entries: []LocalEntry{cap: source.body.locals.len}
	}
	for id in source.body.declarations() {
		lexical.capture(id)
		name := source.body.local(id).name
		previous := lexical.heads[name]
		lexical.entries << LocalEntry{id, previous}
		lexical.heads[name] = lexical.entries.len
	}
	return lexical
}

fn (mut l Lexical) capture(id LocalId) {
	reference := l.source.body.captures.get(id) or { return }
	local := l.resolve(reference) or { return }
	target := l.original(local) or { return }
	l.captures << CaptureTarget{id, target}
}

fn (l &Lexical) original(id LocalId) ?LocalId {
	if l.source.body.local(id).kind != .capture {
		return id
	}
	mut start := 0
	mut end := l.captures.len
	for start < end {
		middle := start + (end - start) / 2
		past := l.captures[middle].id < id
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == l.captures.len {
		return none
	}
	capture := l.captures[start]
	return if capture.id == id { capture.target } else { none }
}

pub fn (l &Lexical) resolve(id ReferenceId) ?LocalId {
	reference := l.source.body.reference(id)
	if reference.receiver != none {
		return none
	}
	name := reference.name
	first := l.visible(id, l.heads[name])?
	return l.binding(id, first)
}

fn (l &Lexical) binding(id ReferenceId, first LocalEntry) ?LocalId {
	body := l.source.body
	if body.visibility(first.id, id) != .visible {
		return none
	}
	kind := body.local(first.id).kind
	compatible := match body.reference(id).kind {
		.type_name, .signature_type { kind in [.type_name, .type_parameter] }
		else { true }
	}
	if !compatible {
		return none
	}
	second := l.visible(id, first.previous) or { return first.id }
	duplicate := body.local(first.id).scope == body.local(second.id).scope
	return if duplicate { none } else { first.id }
}

fn (l &Lexical) visible(id ReferenceId, start int) ?LocalEntry {
	mut cursor := start
	mut found := ?LocalEntry(none)
	for cursor > 0 {
		entry := l.entries[cursor - 1]
		visibility := l.source.body.visibility(entry.id, id)
		found = if visibility != .hidden { entry } else { none }
		cursor = if visibility == .hidden { entry.previous } else { 0 }
	}
	return found
}

pub fn (l &Lexical) definition_at(offset int) ?DefinitionLink {
	site := if declaration := NameSite.at(l.source.locals, offset) {
		declaration
	} else {
		reference := NameSite.at(l.source.references, offset)?
		id := l.resolve(reference.id)?
		NameSite[LocalId]{id, reference.selection}
	}
	target := l.local_target(site.id)?
	return DefinitionLink{site.selection, target}
}

fn (l &Lexical) local_target(id LocalId) ?DefinitionTarget {
	selection := l.source.selection(l.original(id)?)?
	return DefinitionTarget{selection, l.source.owner, selection}
}
