module resolve

import modules.hir { BodySource, LocalId, NameSite, ReferenceId }

struct LocalEntry {
	id       LocalId
	previous int
}

@[noinit]
pub struct Lexical {
	heads   map[string]int
	entries []LocalEntry
pub:
	source BodySource
}

pub fn Lexical.new(source BodySource) Lexical {
	mut heads := map[string]int{}
	mut entries := []LocalEntry{cap: source.body.locals.len}
	for id in source.body.declarations() {
		local := source.body.local(id)
		name := local.name
		entries << LocalEntry{id, heads[name]}
		heads[name] = entries.len
	}
	return Lexical{heads, entries, source}
}

pub fn (l &Lexical) resolve(id ReferenceId) ?LocalId {
	body := l.source.body
	reference := body.reference(id)
	name := reference.name
	mut cursor := l.heads[name]
	mut found := ?LocalId(none)
	for cursor > 0 {
		entry := l.entries[cursor - 1]
		cursor = entry.previous
		if !body.visible(entry.id, id) {
			continue
		}
		local := body.local(entry.id)
		if previous := found {
			duplicate := body.local(previous).scope == local.scope
			return if duplicate { none } else { previous }
		}
		found = entry.id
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
	selection := l.source.selection(site.id)
	target := DefinitionTarget{selection, l.source.owner, selection}
	return DefinitionLink{site.selection, target}
}
