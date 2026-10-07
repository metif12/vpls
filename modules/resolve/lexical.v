module resolve

import modules.hir { BodySource, LocalId, NameSite, ReferenceId }

struct LocalEntry {
	id        LocalId
	duplicate bool
}

struct CaptureTarget {
	id     LocalId
	target LocalId
}

@[noinit]
pub struct Lexical {
mut:
	index    LocalIndex
	captures []CaptureTarget
pub:
	source BodySource
}

pub fn Lexical.new(source BodySource) Lexical {
	mut lexical := Lexical{
		source: source
		index:  LocalIndex.new(source.body)
	}
	for id in source.body.declarations() {
		lexical.capture(id)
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
	first := l.visible(id, reference.name)?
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
	return if first.duplicate { none } else { first.id }
}

fn (l &Lexical) visible(id ReferenceId, name &string) ?LocalEntry {
	body := l.source.body
	i := &l.index
	reference := body.reference(id)
	range := i.names[*name] or { return none }
	order := body.scope_order(reference.scope)
	mut start, mut end := range.start, range.end
	for start < end {
		middle := start + (end - start) / 2
		past := order < body.scope_order(i.scopes[middle].scope)
		start = if past { start } else { middle + 1 }
		end = if past { middle } else { end }
	}
	if start == range.start {
		return none
	}
	mut cursor := LocalScopeId{start - 1}
	for {
		scope := i.scopes[cursor.index]
		if entry := scope.visible(body, id, i.locals) {
			return entry
		}
		cursor = scope.parent or { return none }
	}
	return none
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
	original := l.original(id)?
	selection := l.source.selection(original)?
	symbol := original.symbol(l.source.owner)
	return DefinitionTarget{selection, symbol, selection}
}
