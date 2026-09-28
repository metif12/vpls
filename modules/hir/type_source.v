module hir

import modules.ast { Children, Function }
import modules.syntax { Element, Tree }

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

@[noinit]
pub struct TypeSource {
mut:
	fragments []TypeFragment
	locations []TypeLocation
pub:
	index &Index @[required]
}

pub fn (mut r Registry) types(tree &Tree) !TypeSource {
	index := r.update(Surface.lower(tree))!
	mut source := TypeSource{ index: index }
	mut slot := 0
	mut nodes := tree.walk()
	for slot < index.ids.len {
		node := nodes.next() or { break }
		item := index.surface.items[slot]
		range := index.surface.origins[slot].range
		if node.kind != item.kind || node.start != range.start {
			continue
		}
		source.collect(node, index.ids[slot])
		slot++
	}
	source.locations.sort(a.selection.start < b.selection.start)
	return source
}

fn (mut s TypeSource) collect(node Element, owner ItemId) {
	if function := Function.cast(node) {
		s.append(owner, TypeRefs.lower(function))
		return
	}
	types := node.lookup(.implements_clause) or { node }
	for typ in Children.new[ast.TypeRef](types) {
		s.append(owner, TypeRefs.lower(typ))
	}
}

fn (mut s TypeSource) append(owner ItemId, refs TypeRefs) {
	if refs.names.len == 0 {
		return
	}
	for name in refs.names {
		s.locations << TypeLocation{name.selection, s.fragments.len}
	}
	s.fragments << TypeFragment{owner, refs}
}

pub fn (s &TypeSource) at(offset int) ?TypeFragment {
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
