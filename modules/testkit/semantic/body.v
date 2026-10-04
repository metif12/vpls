module semantic

import modules.hir { BodySource, FileSource, Span }
import modules.resolve { Lexical }

pub struct BodyModel {
pub:
	content string
}

pub fn (m BodyModel) verify(source FileSource) int {
	mut links := 0
	for body in source.bodies {
		links += m.body(body)
	}
	return links
}

fn (m BodyModel) body(body BodySource) int {
	bindings := Lexical.new(body)
	mut links := 0
	for site in body.references {
		links += m.reference(bindings, site.selection)
	}
	return links
}

fn (m BodyModel) reference(bindings &Lexical, selection Span) int {
	link := bindings.definition_at(selection.start) or { return 0 }
	assert link.source == selection
	assert m.name(link.source) == m.name(link.target.selection)
	return 1
}

fn (m BodyModel) name(span Span) string {
	assert span.start >= 0
	assert span.start < span.end
	assert span.end <= m.content.len
	return m.content[span.start..span.end].trim_string_left('@')
}
