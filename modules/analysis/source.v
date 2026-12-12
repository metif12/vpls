module analysis

import modules.task { Control }
import modules.hir {
	BodyId,
	Index,
	Span,
	ItemId,
	NameSite,
	HeaderReference,
}
import modules.syntax { Element, Walk }
import modules.text { Encoding, Range }
import modules.vfs { FileId, View }
import modules.resolve { World, SourceBindings }

@[noinit]
pub struct Source {
	queries &Regions @[required]
pub:
	view View @[required]
}

pub fn (s Source) file_id() FileId {
	return s.view.id
}

pub fn (s Source) index() &Index {
	mut revision := s.queries.revision
	return revision.index()
}

fn (s Source) revise(content string, control Control) !Source {
	view := s.view.with_content(content)!
	mut buffer := s.queries.parsing
	base := s.queries.syntax
	parsed := buffer.revise(base, content, control)!
	mut before := s.queries.revision
	revision := before.next(parsed.tree)
	queries := &Regions{ syntax: parsed, revision: revision, parsing: buffer }
	return Source{queries, view}
}

type RegionTarget = hir.BodyId | Span | syntax.Element

fn (s Source) query_id(target RegionTarget) !BodyId {
	if target is Element && target.kind == .root { return BodyId(0) }
	range := match target {
		BodyId { return target }
		Element { Span{target.start, target.end} }
		Span { target }
	}
	length := s.view.text.content.len
	start, end := range.start, range.end
	if start < 0 || end < start || end > length {
		return error('query range outside source')
	}
	if target is Span && start == 0 && end == length { return BodyId(0) }
	at := if start == length && start > 0 { start - 1 } else { start }
	owner := s.index().owner(Span{at, end}) or { return BodyId(0) }
	return owner.body
}

fn (s Source) select_region(id BodyId) Element {
	mut tree := s.queries.syntax.tree
	for key in [BodyId(0), id]! {
		entry := s.queries.cached(key) or { continue }
		parsed := entry.value.parsed or { continue }
		tree = parsed.tree
		break
	}
	mut walk := tree.walk()
	return s.index().surface.region_node(id, mut walk) or { tree.root() }
}

fn (s Source) region(selection Span, control Control) !Element {
	control.poll(0)!
	id := s.query_id(selection)!
	node := s.select_region(id)
	expanded := s.expand(node, control)!
	if expanded.kind == .root { return expanded }
	if voidptr(expanded.tree) == voidptr(node.tree) { return expanded }
	mut queries := s.queries
	mut entry := queries.query(id)
	entry.value.parsed = ParsedRegion{expanded.tree, none}
	entry.changed()
	return expanded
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

pub interface LocalProjects {
mut:
	project(view View) !&Project
}

pub fn (s Source) local(offset int, projects ?LocalProjects,
	control Control) ?Resolved {
	if control.checkpoint(0) { return none }
	point := Span{offset, offset}
	index := s.index()
	owner := index.owner(point)?
	if index.declaration_at(owner.item, point) != none { return none }
	if s.header(owner.item, point) != none { return none }
	prepared := s.prepare(owner.body, control) or { return none }
	mut body := hir.Body.at(prepared.region.bodies, owner.item) or {
		prepared.region.enclosing(point)?
	}
	if body.shorthand.len > 0 && projects != none {
		mut provider := projects
		project := provider.project(s.view) or { return none }
		body = project.world.argument_scope(body)?
	}
	local := body.definition_at(offset)?
	if body.local(local.site.id).kind == .type_parameter { return none }
	return Resolved{local, s}
}

pub fn (s Source) range(span Span, encoding Encoding) !Range {
	return s.view.text.range(span.start, span.end, encoding)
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

fn (s Source) prepare(site RegionTarget, check Control) !PreparedRegion {
	check.poll(0)!
	key := s.query_id(site)!
	if ready := s.queries.prepared(key) { return ready }
	if site is Element { return s.lower(site, check) }
	node := s.select_region(key)
	return s.lower(s.expand(node, check)!, check)
}

fn (s Source) prepare_body(id BodyId, mut walk Walk,
	control Control) !PreparedRegion {
	if cached := s.queries.prepared(id) { return cached }
	surface := s.index().surface
	tree := s.queries.syntax.tree
	node := surface.region_node(id, mut walk) or { tree.root() }
	return s.lower(s.expand(node, control)!, control)
}

fn (s Source) lower(node Element, control Control) !PreparedRegion {
	mut owner := s.queries
	parse := owner.parsed()
	full := parse != none && voidptr(parse.tree) == voidptr(node.tree)
	epoch := if full { owner.epoch } else { u64(0) }
	mut work := hir.BodyLowering{ control: control }
	previous := if full && node.kind == .root && owner.slots.len > 1 {
		owner.bodies(epoch, control)!
	} else {
		map[int]&hir.Body{}
	}
	region := work.region(s.index(), node, previous)!
	mut entry := owner.query(region.id)
	entry.value.epoch = epoch
	entry.value.prepared = &region
	entry.value.bound = none
	entry.changed()
	if region.id == 0 && owner.slots.len > 1 { owner.discard(BodyId(0)) }
	return PreparedRegion{&region, entry}
}

fn (source Source) bind(target RegionTarget, world &World) !SourceBindings {
	prepared := source.prepare(target, world.control)!
	mut queries := prepared.entry
	if cached := queries.value.bound {
		if bound := cached.in_world(world) { return bound }
	}
	bound := world.bind_source(prepared.region)!
	world.control.poll(0)!
	queries.value.bound = bound.BindingFacts
	queries.changed()
	return bound
}
