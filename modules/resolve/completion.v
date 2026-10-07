module resolve

import modules.hir { ReferenceId }

pub struct LocalCandidate {
pub:
	name string
}

pub struct LocalCompletions {
pub:
	candidates Entries[LocalCandidate]
	incomplete bool
}

pub fn (l &Lexical) completions(id ReferenceId, prefix string,
	limit int) LocalCompletions {
	body := l.source.body
	reference := body.reference(id)
	allowed := match reference.kind {
		.value, .callee { reference.receiver == none }
		else { false }
	}
	if !allowed || limit <= 0 { return LocalCompletions{} }
	locals := l.index.locals
	mut start, mut end := 0, locals.len
	for start < end {
		middle := start + (end - start) / 2
		past := body.local(locals[middle]).name < prefix
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == locals.len { return LocalCompletions{} }
	if !body.local(locals[start]).name.starts_with(prefix) {
		return LocalCompletions{}
	}
	mut candidates := []LocalCandidate{cap: int_min(limit, locals.len - start)}
	mut previous := ''
	for slot in start .. locals.len {
		name := body.local(locals[slot]).name
		if !name.starts_with(prefix) { break }
		if name == previous { continue }
		previous = name
		entry := l.visible(id, name) or { continue }
		local := l.binding(id, entry) or { continue }
		kind := body.local(local).kind
		eligible := match kind {
			.type_name, .type_parameter, .reflection { false }
			.capture { l.original(local) != none }
			else { true }
		}
		if !eligible { continue }
		if candidates.len == limit {
			return LocalCompletions{Entries.from(candidates), true}
		}
		candidates << LocalCandidate{name}
	}
	return LocalCompletions{Entries.from(candidates), false}
}
