module hir

import modules.ast { Children, EnumBody, Function, ValueInitializer }
import modules.syntax { Tree, Walk }

@[noinit]
pub struct TypeFragment {
pub:
	owner      ItemId   @[required]
	references TypeRefs @[required]
}

struct TypeLocation {
	selection Span
	fragment  int
}

struct BodyCoverage {
mut:
	pending []Span
}

fn (mut c BodyCoverage) contains(offset int) bool {
	mut region := c.pending[c.pending.len - 1] or { return false }
	for offset >= region.end {
		c.pending.pop()
		region = c.pending[c.pending.len - 1] or { return false }
	}
	return region.start <= offset
}

@[noinit]
pub struct FileSource {
	locations []TypeLocation
pub:
	index     &Index @[required]
	fragments []TypeFragment
	bodies    []BodySource
}

struct SourceLowering {
	index &Index
mut:
	fragments []TypeFragment
	locations []TypeLocation
}

pub fn (mut r Registry) source(tree &Tree) !FileSource {
	index := r.update(Surface.lower(tree))!
	mut lowering := SourceLowering{ index: index }
	mut bodies := []BodySource{}
	mut covered := BodyCoverage{}
	mut nodes := tree.walk()
	for slot in 0 .. index.ids.len {
		body := lowering.collect(slot, mut nodes, mut covered) or { continue }
		covered.pending << body.range
		bodies << BodySource{ ...body }
	}
	bodies.sort(a.owner < b.owner)
	lowering.locations.sort(a.selection.start < b.selection.start)
	return FileSource{
		index:     index
		fragments: lowering.fragments
		locations: lowering.locations
		bodies:    bodies
	}
}

fn (mut s SourceLowering) collect(slot int, mut nodes Walk,
	mut covered BodyCoverage) ?BodySource {
	kind := s.index.surface.items[slot].kind
	range := s.index.surface.origins[slot].range
	mut node := nodes.seek(kind)?
	for node.start != range.start {
		node = nodes.seek(kind)?
	}
	if covered.contains(node.start) {
		return none
	}
	owner := s.index.ids[slot]
	if function := Function.cast(node) {
		s.append(owner, TypeRefs.lower(function))
		return BodySource.lower(function, owner)
	}
	types := node.lookup(.implements_clause) or { node }
	for typ in Children.new[ast.TypeRef](types) {
		s.append(owner, TypeRefs.lower(typ))
	}
	if enumeration := EnumBody.cast(node) {
		return BodySource.lower(enumeration, owner)
	}
	initializer := ValueInitializer.cast(node)?
	return BodySource.lower(initializer, owner)
}

fn (mut s SourceLowering) append(owner ItemId, refs TypeRefs) {
	if refs.names.len == 0 {
		return
	}
	for name in refs.names {
		s.locations << TypeLocation{name.selection, s.fragments.len}
	}
	s.fragments << TypeFragment{owner, refs}
}

pub fn (s &FileSource) at(offset int) ?TypeFragment {
	mut start := 0
	mut end := s.locations.len
	for start < end {
		middle := start + (end - start) / 2
		past := s.locations[middle].selection.end <= offset
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == s.locations.len {
		return none
	}
	location := s.locations[start]
	return if offset < location.selection.start {
		none
	} else {
		s.fragments[location.fragment]
	}
}

fn (s &FileSource) body(owner ItemId) ?BodySource {
	mut start, mut end := 0, s.bodies.len
	for start < end {
		middle := start + (end - start) / 2
		past := s.bodies[middle].owner < owner
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == s.bodies.len || s.bodies[start].owner != owner {
		return none
	}
	return s.bodies[start]
}
