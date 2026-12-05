module semantic

import modules.hir { Region, Span }

pub struct BodyModel {
pub:
	content string
}

pub fn (m BodyModel) verify(source Region) int {
	mut links := 0
	for body in source.bodies {
		for site in body.reference_sites.ordered {
			span := site.selection
			target := body.definition_at(span.start) or { continue }
			link := target.link
			assert link.source == span
			assert m.name(span) == m.name(link.target.selection)
			links++
		}
	}
	return links
}

fn (m BodyModel) name(span Span) string {
	assert span.start >= 0
	assert span.start < span.end
	assert span.end <= m.content.len
	return m.content[span.start..span.end].trim_string_left('@')
}
