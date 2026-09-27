module analysis

import modules.syntax { Element, Walk }

pub struct Selection {
pub:
	start  int
	end    int
	parent int = -1
}

pub struct Selections {
pub:
	ranges []Selection
	leaves []int
}

struct SelectionPoint {
	offset int
	index  int
}

struct SelectionScope {
	parent int
	end    int
mut:
	walk Walk
}

struct SelectionBuilder {
mut:
	ranges []Selection
	scopes []SelectionScope
}

pub fn (f &File) selections(offsets []int) !Selections {
	if offsets.len == 0 {
		return Selections{}
	}
	if offsets.any(it < 0 || it > f.text.content.len) {
		return error('selection offset outside text')
	}
	mut points := []SelectionPoint{cap: offsets.len}
	mut ordered := true
	for index, offset in offsets {
		points << SelectionPoint{offset, index}
		ordered = ordered && (index == 0 || offsets[index - 1] <= offset)
	}
	if !ordered {
		points.sort(a.offset < b.offset)
	}
	root := f.syntax.tree.root()
	mut builder := SelectionBuilder{
		ranges: [Selection{root.start, root.end, -1}]
		scopes: [SelectionScope{0, root.end, root.children()}]
	}
	mut leaves := []int{len: points.len}
	for point in points {
		offset := int_min(point.offset, int_max(0, root.end - 1))
		leaves[point.index] = builder.seek(offset)
	}
	return Selections{builder.ranges, leaves}
}

fn (mut b SelectionBuilder) seek(offset int) int {
	for b.scopes.len > 1 {
		if offset < b.scopes.last().end {
			break
		}
		b.scopes.delete_last()
	}
	for {
		index := b.scopes.len - 1
		parent := b.scopes[index].parent
		node := b.scopes[index].walk.next() or { return parent }
		if node.end <= offset {
			continue
		}
		selected := b.include(node, parent)
		b.scopes << SelectionScope{selected, node.end, node.children()}
	}
}

fn (mut b SelectionBuilder) include(node Element, parent int) int {
	if node.kind == .token && node.token == .whitespace {
		return parent
	}
	outer := b.ranges[parent]
	if node.start == outer.start && node.end == outer.end {
		return parent
	}
	index := b.ranges.len
	b.ranges << Selection{node.start, node.end, parent}
	return index
}
