module hir

import modules.syntax { Element }

@[noinit]
pub struct TypeName {
pub:
	reference TypeId @[required]
	selection Span   @[required]
}

fn TypeName.lower(node Element, reference TypeId) ?TypeName {
	mut last := if node.kind == .token { ?Element(node) } else { none }
	for child in node.children() {
		significant := child.kind == .token && !child.token.is_trivia()
		last = if significant { child } else { last }
	}
	token := last?
	word := token.token == .identifier || token.token.is_keyword()
	selection := Span{token.start, token.end}
	return if word { TypeName{reference, selection} } else { none }
}

pub fn (t &TypeRefs) name_at(offset int) ?TypeName {
	mut start := 0
	mut end := t.names.len
	for start < end {
		middle := start + (end - start) / 2
		name := t.names[middle]
		match true {
			offset < name.selection.start { end = middle }
			offset >= name.selection.end { start = middle + 1 }
			else { return name }
		}
	}
	return none
}
