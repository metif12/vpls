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

type RegionTarget = Span | syntax.Element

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

@[params]
pub struct LocalLookup {
pub:
	control  Control
	projects ?LocalProjects
}

pub fn (source Source) local(offset int, lookup LocalLookup) ?Resolved {
	if lookup.control.checkpoint(0) { return none }
	point := Span{offset, offset}
	index := source.index()
	owner := index.owner(point)?
	if index.declaration_at(owner.item, point) != none { return none }
	if source.header(owner.item, point) != none { return none }
	prepared := source.prepare(point, lookup.control) or { return none }
	mut body := hir.Body.at(prepared.region.bodies, owner.item) or {
		prepared.region.enclosing(point)?
	}
	if body.shorthand.len > 0 && lookup.projects != none {
		mut provider := lookup.projects?
		project := provider.project(source.view) or { return none }
		body = project.world.argument_scope(body)?
	}
	local := body.definition_at(offset)?
	if body.local(local.site.id).kind == .type_parameter { return none }
	return Resolved{local, source}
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

fn (source Source) prepare(selection RegionTarget, control Control) !PreparedRegion {
	control.poll(0)!
	key := source.query_id(selection)!
	if ready := source.queries.prepared(key) { return ready }
	node := match selection {
		Element { selection }
		Span { source.expand(source.select_region(key), control)! }
	}
	return source.lower(node, control)
}

fn (s Source) prepare_body(id BodyId, mut walk Walk,
	control Control) !PreparedRegion {
	if cached := s.queries.prepared(id) { return cached }
	surface := s.index().surface
	tree := s.queries.syntax.tree
	node := surface.region_node(id, mut walk) or { tree.root() }
	return s.lower(s.expand(node, control)!, control)
}

fn (source Source) lower(node Element, control Control) !PreparedRegion {
	mut owner := source.queries
	epoch := owner.epoch_of(node)
	lowered := owner.lower(node, epoch, control)!
	control.poll(0)!
	mut queries := owner.query(lowered.id)
	queries.value.epoch = epoch
	queries.value.prepared = &lowered
	queries.value.bound = none
	queries.changed()
	if lowered.id == 0 && owner.slots.len > 1 { owner.discard(BodyId(0)) }
	return PreparedRegion{&lowered, queries}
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
