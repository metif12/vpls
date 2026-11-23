module analysis

import modules.task { Control }
import modules.hir {
	BodyId,
	Index,
	Span,
	Region,
	Registry,
	LocalCompletions,
	ItemId,
	NameSite,
	TypeReference,
	TypeRefs,
	LocalRename,
}
import modules.syntax { Element }
import modules.text { Encoding, Range }
import modules.vfs { View }
import strings
import modules.resolve { World, SourceBindings }
import modules.ast { Function, Call }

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

fn (s Source) query_id(selection Span) BodyId {
	region := s.query_region(selection)
	owner := s.index().owner(region) or { return BodyId(0) }
	return BodyId(owner.ordinal)
}

fn (s Source) query_region(region Span) Span {
	length := s.view.text.content.len
	if length == 0 || region.start != length || region.end != length {
		return region
	}
	return Span{length - 1, length}
}

fn (s Source) region(selection Span, control Control) !Element {
	length := s.view.text.content.len
	outside := selection.start < 0 || selection.end > length
	if outside || selection.end < selection.start {
		return error('query range outside source')
	}
	selected := s.query_region(selection)
	parsed := s.queries.parsed() or { s.queries.syntax }
	whole := selected.start == 0 && selected.end == length
	node := if whole {
		parsed.tree.root()
	} else {
		selected.declaration(parsed.tree)
	}
	if parsed.entry == .file {
		return node
	}
	mut pending := node.walk()
	if pending.seek(.unparsed_body) == none { return node }
	mut scratch := s.queries.parsing
	if node.kind == .root {
		complete := scratch.source(s.view.text.content, .file, control)!
		mut queries := s.queries
		queries.input(complete)
		return complete.tree.root()
	}
	content := s.view.text.content.substr_unsafe(node.start, node.end)
	fragment := scratch.source(content, .file, control)!
	tree := fragment.tree.in_source(s.view.text.content, node.start)!
	if replacement := tree.root().children().only_node() {
		if replacement.kind == node.kind { return replacement }
	}
	return s.region(Span{0, length}, control)
}

pub fn (source Source) local(offset int, control Control) ?Resolved {
	if control.checkpoint(0) {
		return none
	}
	point := Span{offset, offset}
	owner := source.index().owner(point)?
	for id in [BodyId(owner.ordinal), BodyId(0)]! {
		memo := source.queries.cached(id) or { continue }
		bound := memo.value.bound or { continue }
		local := bound.local_at(offset)?
		return Resolved{local, source.view.text}
	}

	if source.index().declaration_at(owner, point) != none { return none }
	if source.header(owner, point) != none { return none }
	prepared, _ := source.prepare(point, control) or { return none }
	for body in prepared.bodies {
		covered := if body.range.contains(point) {
			true
		} else if origin := source.index().origin(body.owner) {
			origin.range.contains(point)
		} else {
			false
		}
		if !covered { continue }
		local := body.definition_at(offset) or { continue }
		if body.local(local.site.id).kind == .type_parameter {
			continue
		}
		return Resolved{local, source.view.text}
	}
	return none
}

pub fn (s Source) range(span Span, encoding Encoding) !Range {
	return s.view.text.range(span.start, span.end, encoding)
}

pub fn (source Source) completions(offset int, limit int,
	control Control) !Completions {
	control.check()!
	source.view.text.position(offset, .utf8)!
	if limit <= 0 {
		return error('completion limit must be positive')
	}
	region := Span{offset, offset}
	empty := Completions{ range: region }
	root := source.region(region, control)!
	site := CompletionSite.at(root, offset) or { return empty }
	semantics, _ := source.prepare(root, control)!
	body := site.enclosing(semantics) or { return empty }
	if found := site.collect(body, limit) {
		return Completions{found, site.range}
	}
	origin := semantics.index.origin(body.owner) or {
		return error('missing completion function origin')
	}
	original := source.view.text.content
	scope := origin.range
	hole := 'vpls_completion'
	capacity := scope.end - scope.start + hole.len + 1
	mut content := strings.new_builder(capacity)
	content.write_string(original.substr_unsafe(scope.start, site.range.start))
	content.write_string(hole)
	content.write_string(original.substr_unsafe(site.range.end, scope.end))
	mut buffer := source.queries.parsing
	parsed := buffer.source(content.str(), .file, control)!
	mut registry := Registry{ file: semantics.index.file }
	recovered := registry.source(parsed.tree)!
	start := site.range.start - scope.start
	replacement := CompletionSite{Span{start, start}, site.prefix}
	missing := Completions{ range: site.range }
	partial := replacement.enclosing(recovered) or { return missing }
	found := replacement.collect(partial, limit) or { LocalCompletions{} }
	return Completions{found, site.range}
}

fn (source Source) project_cost() uint {
	surface := source.index().surface
	count := uint(surface.items.len + surface.name_count)
	return sizeof(Source) + count * sizeof(resolve.Definition)
}

fn (s Source) header(owner ItemId, point Span) ?TypeReference {
	origin := s.index().origin(owner)?
	if !origin.signature.contains(point) { return none }
	mut queries := s.queries
	mut query := queries.query(BodyId(owner.ordinal))
	types := query.value.types or {
		node := origin.range.declaration(s.queries.syntax.tree)
		function := Function.cast(node)?
		refs := TypeRefs.lower(function)
		query.value.types = refs
		query.changed()
		refs
	}
	site := NameSite.at(types.sites, point.start)?
	return TypeReference{s.index(), owner, site.selection, site.id}
}

fn (source Source) prepare(selection RegionTarget, control Control) !(&Region, &RegionEntry) {
	control.check()!
	selected := Span{selection.start, selection.end}
	length := source.view.text.content.len
	whole := match selection {
		Element { selection.kind == .root }
		Span { selected.start == 0 && selected.end == length }
	}
	key := if whole { BodyId(0) } else { source.query_id(selected) }
	for id in [key, BodyId(0)]! {
		query := source.queries.cached(id) or { continue }
		if cached := query.value.prepared { return cached, query }
	}
	node := match selection {
		Element { selection }
		Span { source.region(selection, control)! }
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

pub fn (source Source) prepare_rename(offset int, parsed &File,
	control Control) !RenameTarget {
	if voidptr(source.view.text) != voidptr(parsed.text) {
		return error('rename snapshot mismatch')
	}
	if parsed.syntax.entry != .file {
		return error('rename requires complete syntax')
	}
	mut queries := source.queries
	queries.input(parsed.syntax)
	resolved := source.local(offset, control) or {
		return error('no resolved name at rename position')
	}
	site := resolved.site
	origin := source.index().origin(site.source.owner) or {
		return error('missing enclosing declaration')
	}
	region := parsed.rename_region(origin.range)!
	local := LocalRename.new(site)!
	selection := resolved.link.source
	target := RenameTarget{local, region, source, selection}
	target.coverage(local.name)!
	return target
}

@[noinit]
pub struct CallSite {
	view     View
	offset   int
	argument int
}

pub fn (s Source) call(offset int, control Control) ?CallSite {
	if control.checkpoint(0) {
		return none
	}
	prepared := s.region(Span{offset, offset}, control) or { return none }
	call := Call.at(prepared, offset)?
	name := call.name()?
	return CallSite{s.view, name.start, call.argument}
}
