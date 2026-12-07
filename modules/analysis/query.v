module analysis

import modules.hir {
	Body,
	BodyId,
	ItemId,
	IndexRevision,
	NameSite,
	Region,
	Span,
	HeaderRefs,
}
import modules.parser { Parse, ParseBuffer }
import modules.resolve {
	World,
	BindingFacts,
	BindingSites,
	NameQuery,
	SourceBindings,
}
import modules.storage { Cache }
import modules.task { Control }
import modules.syntax { Element, Walk }
import modules.vfs { FileId }

type RegionEntry = storage.CacheEntry[RegionMemo]

struct ParsedRegion {
	tree &syntax.Tree
	file ?&Parse
}

struct RegionMemo {
	id    BodyId
	owner &Regions
mut:
	epoch    u64
	parsed   ?ParsedRegion
	header   ?HeaderRefs
	prepared ?&Region
	bound    ?BindingFacts
}

fn (v &RegionMemo) cache_cost() uint {
	mut cost := uint(1)
	if types := v.header {
		cost += uint(types.sites.cap) * sizeof(NameSite[string])
		for site in types.sites { cost += uint(site.id.len) }
	}
	if bound := v.bound {
		cost += bound.cache_cost()
	}
	if parsed := v.parsed {
		cost += parsed.tree.packed_bytes()
		if file := parsed.file { cost += uint(file.tree.source.len) }
	}
	prepared := v.prepared or { return cost }
	for body in prepared.bodies {
		cost += body.cache_cost()
	}
	return cost
}

fn (v RegionMemo) retained(limit uint) ?RegionMemo {
	if limit == 0 || v.prepared == none { return none }
	if v.cache_cost() <= limit { return none }
	mut reduced := RegionMemo{ ...v, bound: none }
	if v.bound != none && reduced.cache_cost() <= limit { return reduced }
	if v.parsed == none && v.header == none { return none }
	reduced.prepared = none
	return if reduced.cache_cost() <= limit { reduced } else { none }
}

struct PreparedRegion {
	region &Region
	entry  &RegionEntry
}

fn (p PreparedRegion) candidates(name string, world &World) !BindingSites {
	if cached := p.entry.value.bound {
		if bound := cached.in_world(world) { return bound.names }
	}
	query := NameQuery{ source: p.region, name: name }
	return query.candidates(world)
}

@[heap]
struct Regions {
	syntax   &Parse @[required]
	parsing  &ParseBuffer = &ParseBuffer{ limit: 1024 * 1024 }
	revision &IndexRevision @[required]
mut:
	epoch u64
	slots map[BodyId]&RegionEntry
	cache ?&Cache[RegionMemo]
}

fn (mut q Regions) input(parsed &Parse) {
	if parsed.entry != .file { return }
	if previous := q.parsed() {
		if voidptr(previous) == voidptr(parsed) { return }
	}
	mut query := q.query(BodyId(0))
	q.epoch++
	query.value.parsed = ParsedRegion{parsed.tree, parsed}
	query.changed()
}

fn (q &Regions) epoch_of(node Element) u64 {
	root := q.parsed() or { return 0 }
	return if voidptr(root.tree) == voidptr(node.tree) { q.epoch } else { 0 }
}

struct CachedBodies {
mut:
	work     hir.BodyLowering
	previous map[int]&Body
}

fn (mut b CachedBodies) body(node Element, owner ItemId) ?&Body {
	if body := b.previous[owner.ordinal] { return body }
	return b.work.body(node, owner)
}

fn (q &Regions) lower(node Element, epoch u64, control Control) !Region {
	mut revision := q.revision
	index := revision.index()
	if node.kind != .root || epoch == 0 || q.slots.len <= 1 {
		return index.lower(node, control)
	}
	work := hir.BodyLowering{ control: control }
	mut bodies := CachedBodies{ work: work }
	for _, entry in q.slots {
		control.check()!
		if entry.value.epoch != epoch { continue }
		region := entry.value.prepared or { continue }
		for body in region.bodies { bodies.previous[body.owner.ordinal] = body }
	}
	return index.region(node, control, mut bodies)
}

fn (q &Regions) cached(id BodyId) ?&RegionEntry {
	mut entry := q.slots[id] or { return none }
	entry.touch()
	return entry
}

fn (q &Regions) prepared(key BodyId) ?PreparedRegion {
	for id in [key, BodyId(0)]! {
		entry := q.cached(id) or { continue }
		if region := entry.value.prepared { return PreparedRegion{region, entry} }
	}
	return none
}

fn (q &Regions) parsed() ?&Parse {
	return q.cached(BodyId(0))?.value.parsed?.file
}

fn (mut q Regions) query(id BodyId) &RegionEntry {
	if entry := q.cached(id) { return entry }
	mut cache := q.cache or {
		q.discard(none)
		&Cache[RegionMemo]{}
	}
	entry := cache.insert(RegionMemo{ id: id, owner: q })
	q.slots[id] = entry
	return entry
}

fn (mut q Regions) discard(keep ?BodyId) {
	if q.slots.len == 0 { return }
	mut slots := q.slots.move()
	for id, mut entry in slots {
		if keep != none && id == keep {
			q.slots[id] = entry
		} else {
			entry.remove()
		}
	}
}

fn (mut q Regions) detach() {
	q.discard(none)
	q.cache = none
}

fn (mut q Regions) remove(id BodyId) {
	mut entry := q.slots[id] or { return }
	entry.remove()
	q.slots.delete(id)
}

struct BoundRange {
	project &Project
	source  SourceBindings
	root    Element
	range   Span
}

struct RegionBuffers {
mut:
	bodies   hir.BodyLowering
	bindings resolve.BindingBuffer
}

struct SyntaxWindow {
	range   Span
	control Control
	kind    ?syntax.Kind
mut:
	walk Walk
	step int
}

fn (mut w SyntaxWindow) next() ?Element {
	for {
		if w.control.checkpoint(w.step) { return none }
		w.step++
		node := w.walk.next()?
		if node.start >= w.range.end { return none }
		before := node.end <= w.range.start
		if before { w.walk.skip_children(node) }
		kind := w.kind or { node.kind }
		if !before && kind == node.kind { return node }
	}
	return none
}

struct RangeQuery {
	SyntaxWindow
	project &Project
	input   Source
mut:
	buffers ?&RegionBuffers
	slot    int
}

fn (p &Project) regions(file FileId, range Span, detail resolve.BindingDetail) !RangeQuery {
	input := p.source(file) or { return error('missing source') }
	id := input.query_id(range)!
	root := input.select_region(id)
	outline := input.queries.syntax
	length := uint(input.view.text.content.len)
	large := length > input.queries.parsing.limit && root.kind == .root
	original := voidptr(root.tree) == voidptr(outline.tree)
	mut walk := Walk.single(root)
	mut buffers := ?&RegionBuffers(none)
	if large && original && outline.entry == .declarations {
		bindings := resolve.BindingBuffer{ detail: detail }
		bodies := hir.BodyLowering{ control: p.world.control }
		buffers = &RegionBuffers{bodies, bindings}
		walk = root.walk()
	}
	window := SyntaxWindow{range, p.world.control, none, walk, 0}
	return RangeQuery{window, p, input, buffers, 0}
}

fn (mut q RangeQuery) next() ?Element {
	if q.range.start == q.range.end { return none }
	surface := &q.input.index().surface
	origins := surface.origins
	for {
		node := q.SyntaxWindow.next()?
		if q.buffers == none { return node }
		if node.kind in [.token, .unparsed_body] { return node }
		for q.slot < origins.len {
			if origins[q.slot].range.end > node.start { break }
			q.slot++
		}
		if q.slot == origins.len { continue }
		if origins[q.slot].range != Span{node.start, node.end} { continue }
		if surface.items[q.slot].kind != node.kind { continue }
		q.walk.skip_children(node)
		return node
	}
	return none
}

fn (mut q RangeQuery) bind(node Element) !BoundRange {
	world := q.project.world
	input := q.input
	root := input.expand(node, world.control)!
	portion := Span{int_max(node.start, q.range.start), q.range.end}
	if q.buffers != none && root.kind == .root {
		q.walk.skip_children(input.queries.syntax.tree.root())
		q.buffers = none
	}
	source := if mut buffers := q.buffers {
		index := input.index()
		region := index.region(root, world.control, mut buffers.bodies)!
		buffers.bindings.bind(world, &region)!
	} else {
		input.bind(root, world)!
	}
	return BoundRange{q.project, source, root, portion}
}
