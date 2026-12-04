module analysis

import modules.task { Control }
import modules.hir {
	BodyId,
	Index,
	Span,
	Region,
	ItemId,
	NameSite,
	HeaderReference,
}
import modules.syntax { Element }
import modules.text { Encoding, Range }
import modules.vfs { View }
import modules.resolve { World, SourceBindings }

type RegionTarget = Span | syntax.Element

@[noinit]
pub struct Source {
	queries &Regions @[required]
pub:
	view View @[required]
}

pub fn (s Source) index() &Index {
	return s.queries.index
}

fn (s Source) revise(content string, control Control) !Source {
	view := s.view.with_text(text.Snapshot.new(content)!)
	mut buffer := s.queries.parsing
	base := s.queries.syntax
	parsed := buffer.revise(base, content, control)!
	index := s.index().revise(base.tree, parsed.tree)
	queries := &Regions{ syntax: parsed, index: index, parsing: buffer }
	return Source{queries, view}
}

fn (s Source) query_id(target RegionTarget) !BodyId {
	length := s.view.text.content.len
	start, end := target.start, target.end
	if start < 0 || end < start || end > length {
		return error('query range outside source')
	}
	whole := match target {
		Element { target.kind == .root }
		Span { start == 0 && end == length }
	}
	if whole { return BodyId(0) }
	at := if start == length && start > 0 { start - 1 } else { start }
	index := s.index()
	owner := index.owner(Span{at, end}) or { return BodyId(0) }
	return owner.body
}

fn (s Source) select_region(id BodyId) Element {
	parsed := s.queries.parsed() or { s.queries.syntax }
	tree := parsed.tree
	return s.index().surface.region_node(id, tree) or { tree.root() }
}

fn (s Source) region(selection Span, control Control) !Element {
	id := s.query_id(selection)!
	return s.expand(s.select_region(id), control)
}

fn (s Source) expand(node Element, control Control) !Element {
	outline := s.queries.syntax
	if outline.entry == .file || voidptr(node.tree) != voidptr(outline.tree) {
		return node
	}
	mut pending := node.walk()
	if pending.seek(.unparsed_body) == none { return node }
	mut scratch := s.queries.parsing
	source := s.view.text.content
	if node.kind !in [.root, .unparsed_body] {
		fragment := scratch.source(node.borrowed_text(), .file, control)!
		if child := fragment.declaration_in(node) { return child }
	}
	complete := scratch.source(source, .file, control)!
	mut queries := s.queries
	queries.input(complete)
	return complete.tree.root()
}

pub fn (source Source) local(offset int, control Control) ?Resolved {
	if control.checkpoint(0) {
		return none
	}
	point := Span{offset, offset}
	index := source.index()
	owner := index.owner(point)?
	regions := [owner.body, BodyId(0)]!
	for id in regions {
		memo := source.queries.cached(id) or { continue }
		bound := memo.value.bound or { continue }
		local := bound.local_at(offset)?
		return Resolved{local, source}
	}

	if index.declaration_at(owner.item, point) != none { return none }
	if source.header(owner.item, point) != none { return none }
	prepared, _ := source.prepare(point, control) or { return none }
	for body in prepared.bodies {
		origin := prepared.index.origin(body.owner) or { continue }
		if !origin.range.contains(point) { continue }
		local := body.definition_at(offset) or { continue }
		if body.local(local.site.id).kind == .type_parameter {
			continue
		}
		return Resolved{local, source}
	}
	return none
}

pub fn (s Source) range(span Span, encoding Encoding) !Range {
	return s.view.text.range(span.start, span.end, encoding)
}

fn (source Source) project_cost() uint {
	surface := source.index().surface
	count := uint(surface.items.len + surface.name_count)
	return sizeof(Source) + count * sizeof(resolve.Definition)
}

fn (s Source) header(owner ItemId, point Span) ?HeaderReference {
	index := s.index()
	origin := index.origin(owner)?
	if !origin.signature.contains(point) { return none }
	mut queries := s.queries
	mut query := queries.query(BodyId(owner.ordinal))
	refs := query.value.header or {
		found := index.header_refs(owner, queries.syntax.tree)?
		query.value.header = found
		query.changed()
		found
	}
	site := NameSite.at(refs.sites, point.start)?
	return HeaderReference{index, owner, site.selection, site.id}
}

fn (source Source) prepare(selection RegionTarget, control Control) !(&Region, &RegionEntry) {
	control.check()!
	key := source.query_id(selection)!
	regions := [key, BodyId(0)]!
	for id in regions {
		query := source.queries.cached(id) or { continue }
		if cached := query.value.prepared { return cached, query }
	}
	node := match selection {
		Element { selection }
		Span { source.expand(source.select_region(key), control)! }
	}
	mut owner := source.queries
	inputs := owner.inputs(node, control)
	lowered := source.index().lower(node, inputs)!
	control.check()!
	mut queries := owner.query(lowered.id)
	queries.value.prepared = &lowered
	queries.value.bound = none
	queries.changed()
	if lowered.id == 0 { owner.discard(1) }
	return &lowered, queries
}

fn (source Source) bind(target RegionTarget, world &World) !SourceBindings {
	prepared, mut queries := source.prepare(target, world.control)!
	if cached := queries.value.bound {
		if bound := cached.in_world(world) { return bound }
	}
	bound := world.bind_source(prepared)!
	world.control.check()!
	queries.value.bound = bound.BindingFacts
	queries.changed()
	return bound
}
