module hir

import modules.ast {
	Children,
	DeclarationKind,
	EnumBody,
	Function,
	ValueInitializer,
}
import modules.syntax { Element, Tree, Walk }

@[noinit]
pub struct TypeFragment {
pub:
	owner      ItemId   @[required]
	references TypeRefs @[required]
}

type ItemSlot = int

struct TypeLocation {
	selection Span
	fragment  int
}

struct BodyCoverage {
mut:
	pending []Span
}

@[noinit]
pub struct FileSource {
	locations []TypeLocation
	owner     ?ItemSlot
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
	return index.source(tree.root())!
}

pub fn (index &Index) source(root Element) !FileSource {
	mut lowering := SourceLowering{ index: index }
	mut bodies := []BodySource{}
	mut covered := BodyCoverage{}
	mut owner := ?ItemSlot(none)
	mut nodes := root.walk()
	for slot in 0 .. index.ids.len {
		range := index.surface.origins[slot].range
		if range.start < root.start { continue }
		if range.end > root.end { continue }
		exact := range.start == root.start && range.end == root.end
		if exact && index.surface.items[slot].kind == root.kind {
			owner = ItemSlot(slot)
		}
		body := lowering.collect(slot, mut nodes, mut covered) or { continue }
		covered.pending << body.range
		bodies << BodySource{ ...body }
	}
	if root.kind != .root && owner == none {
		return error('syntax region does not belong to declaration index')
	}
	bodies.sort(a.owner < b.owner)
	lowering.locations.sort(a.selection.start < b.selection.start)
	return FileSource{
		index:     index
		owner:     owner
		fragments: lowering.fragments
		locations: lowering.locations
		bodies:    bodies
	}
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

pub fn (s &FileSource) slots() (int, int) {
	owner := s.owner or { return 0, s.index.ids.len }
	start := int(owner)
	region := s.index.surface.origins[start].range
	mut end := start + 1
	for end < s.index.ids.len {
		next := s.index.surface.origins[end].range
		if next.start >= region.end { break }
		end++
	}
	return start, end
}

pub fn (s &FileSource) region() ?Span {
	owner := s.owner?
	return s.index.surface.origins[int(owner)].range
}

pub fn (s Span) declaration(tree &Tree) Element {
	root := tree.root()
	at_end := s.start == s.end && s.end == root.end
	mut walk := root.children()
	for {
		node := walk.next() or { return root }
		region := Span{node.start, node.end}
		terminal := at_end && node.end == s.end
		if !region.contains(s) && !terminal { continue }
		if DeclarationKind.from(node.kind) != none { return node }
		if node.kind == .token { return root }
		walk = node.children()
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

fn (mut c BodyCoverage) contains(offset int) bool {
	mut region := c.pending[c.pending.len - 1] or { return false }
	for offset >= region.end {
		c.pending.pop()
		region = c.pending[c.pending.len - 1] or { return false }
	}
	return region.start <= offset
}
