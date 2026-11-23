module semantic

import modules.hir { Body, LocalId, NameSite, ReferenceId, Region, Span }

pub fn local_sites(body &Body) []NameSite[LocalId] {
	mut sites := []NameSite[LocalId]{}
	for id in body.declarations() {
		span := body.local_sites.selection(id) or { continue }
		sites << NameSite[LocalId]{id, span}
	}
	sites.sort(a.selection.start < b.selection.start)
	return sites
}

pub fn reference_sites(body &Body) []NameSite[ReferenceId] {
	mut sites := []NameSite[ReferenceId]{}
	for id in body.uses() {
		selection := body.reference_sites.selection(id) or { continue }
		sites << NameSite[ReferenceId]{id, selection}
	}
	sites.sort(a.selection.start < b.selection.start)
	return sites
}

pub struct BodyModel {
pub:
	content string
}

pub fn (m BodyModel) verify(source Region) int {
	mut links := 0
	for slot in 0 .. source.bodies.len {
		body := source.bodies[slot]
		links += m.body(body)
	}
	return links
}

fn (m BodyModel) body(body &Body) int {
	mut links := 0
	for site in reference_sites(body) {
		links += m.reference(body, site.selection)
	}
	return links
}

fn (m BodyModel) reference(bindings &Body, selection Span) int {
	link := (bindings.definition_at(selection.start) or { return 0 }).link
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
