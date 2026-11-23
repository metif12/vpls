module analysis

import modules.hir { BodySource, BodyId, Index, NameSite, Region, Span, TypeRefs }
import modules.parser { Parse, ParseBuffer }
import modules.resolve { World, BindingFacts, BindingSites, NameQuery, SourceBindings }
import modules.storage { Cache }
import modules.task { Control }
import modules.sequence { partition_point }
import modules.syntax { Element, Walk }
import modules.vfs { FileId }

type RegionEntry = storage.CacheEntry[RegionMemo]

struct ParsedRegions {
	file   &Parse
	source BodySource
}

struct RegionMemo {
	id    BodyId
	owner &Regions
mut:
	parsed   ?ParsedRegions
	types    ?TypeRefs
	prepared ?&Region
	bound    ?BindingFacts
}

fn (v &RegionMemo) cache_cost() uint {
	mut cost := uint(1)
	if types := v.types {
		cost += uint(types.sites.cap) * sizeof(NameSite[string])
		for site in types.sites { cost += uint(site.id.len) }
	}
	if bound := v.bound {
		cost += bound.cache_cost()
	}
	if full := v.parsed { cost += uint(full.file.tree.source.len) }
	prepared := v.prepared or { return cost }
	for body in prepared.bodies {
		cost += body.cache_cost()
	}
	return cost
}

fn (m &RegionMemo) candidates(query NameQuery, world &World) !BindingSites {
	if cached := m.bound {
		if bound := cached.in_world(world) { return bound.names }
	}
	return query.candidates(world)
}

@[heap]
struct Regions {
	syntax  &Parse @[required]
	parsing &ParseBuffer = &ParseBuffer{ limit: 1024 * 1024 }
pub:
	index &Index @[required]
mut:
	slots []&RegionEntry
	cache ?&Cache[RegionMemo]
}

fn (mut q Regions) input(parsed &Parse) {
	if parsed.entry != .file { return }
	mut query := q.query(BodyId(0))
	if previous := query.value.parsed {
		if voidptr(previous.file) == voidptr(parsed) { return }
	}
	source := BodySource{ tree: parsed.tree }
	query.value.parsed = ParsedRegions{parsed, source}
	query.changed()
}

fn (q &Regions) inputs(node syntax.Element, control Control) hir.RegionInputs {
	empty := hir.RegionInputs{ control: control }
	root := q.cached(BodyId(0)) or { return empty }
	parsed := root.value.parsed or { return empty }
	mut regions := []&Region{}
	base := hir.RegionInputs{ control: control, source: parsed.source }
	if node.kind != .root { return base }
	for entry in q.slots {
		if region := entry.value.prepared { regions << region }
	}
	return hir.RegionInputs{ ...base, regions: regions }
}

fn (q &Regions) slot(id BodyId) int {
	before := fn (entry &RegionEntry, key BodyId) bool {
		return entry.value.id < key
	}
	return partition_point(q.slots, id, before)
}

fn (q &Regions) cached(id BodyId) ?&RegionEntry {
	mut entry := q.slots[q.slot(id)] or { return none }
	if entry.value.id != id { return none }
	entry.touch()
	return entry
}

fn (q &Regions) parsed() ?&Parse {
	return q.cached(BodyId(0))?.value.parsed?.file
}

fn (mut q Regions) query(id BodyId) &RegionEntry {
	if entry := q.cached(id) { return entry }
	mut cache := q.cache or {
		q.discard(0)
		&Cache[RegionMemo]{}
	}
	entry := cache.insert(RegionMemo{ id: id, owner: q })
	q.slots.insert(q.slot(id), entry)
	return entry
}

fn (mut q Regions) discard(keep int) {
	if keep == q.slots.len { return }
	for slot in keep .. q.slots.len {
		mut entry := q.slots[slot]
		entry.remove()
	}
	q.slots.delete_many(keep, q.slots.len - keep)
	if keep == 0 { q.slots = [] }
}

fn (mut q Regions) detach() {
	q.discard(0)
	q.cache = none
}

fn (mut q Regions) remove(id BodyId) {
	slot := q.slot(id)
	mut entry := q.slots[slot] or { return }
	if entry.value.id != id { return }
	entry.remove()
	q.slots.delete(slot)
}

struct BoundRange {
	project &Project
	source  SourceBindings
	root    Element
	range   Span
}

struct RangeQuery {
	project &Project
	input   Source
	range   Span
	split   bool
mut:
	walk Walk
	slot int
	step int
}

fn (p &Project) regions(file FileId, range Span) !RangeQuery {
	input := p.source(file) or { return error('missing source') }
	root := input.select_region(range)!
	outline := input.queries.syntax
	length := uint(input.view.text.content.len)
	large := length > input.queries.parsing.limit && root.kind == .root
	original := voidptr(root.tree) == voidptr(outline.tree)
	split := large && original && outline.entry == .declarations
	walk := if split { root.walk() } else { Walk.single(root) }
	return RangeQuery{p, input, range, split, walk, 0, 0}
}

fn (mut q RangeQuery) next() ?Element {
	if q.range.start == q.range.end { return none }
	surface := &q.input.index().surface
	origins := surface.origins
	control := q.project.world.control
	for {
		if control.checkpoint(q.step) { return none }
		q.step++
		node := q.walk.overlapping(q.range.start, q.range.end, control)?
		if !q.split || node.kind in [.token, .unparsed_body] { return node }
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
	source := if q.split && root.kind != .root {
		region := input.index().lower(root, control: world.control)!
		world.bind_source(&region)!
	} else {
		input.bind(root, world)!
	}
	if q.split && root.kind == .root {
		q.walk.skip_children(input.queries.syntax.tree.root())
	}
	portion := Span{int_max(node.start, q.range.start), q.range.end}
	return BoundRange{q.project, source, root, portion}
}
