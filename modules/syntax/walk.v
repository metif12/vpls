module syntax

import modules.task { Control }

@[noinit]
pub struct Walk {
	tree &Tree
	end  int
	deep bool
mut:
	index  int
	offset int
}

pub fn (w Walk) replace(source string, replacement Element) !&Tree {
	if w.tree.base != 0 || w.tree.entry(0).width != w.tree.source.len {
		return error('replacement requires a complete source tree')
	}
	ordered := w.index > 0 && w.index <= w.end
	if w.deep || !ordered || w.end > w.tree.len() {
		return error('replacement requires sibling boundaries within the root')
	}
	mut removed := 0
	mut scan := w
	for node in scan {
		removed += node.end - node.start
	}
	inserted := replacement.end - replacement.start
	width := inserted - removed
	if source.len != w.tree.source.len + width {
		return error('replacement source length mismatch')
	}
	segment := if replacement.kind == .root {
		replacement.children()
	} else {
		Walk.single(replacement)
	}
	mut end := segment.end
	last := segment.tree.entry(end - 1)
	eof := last.kind == .token && last.token == .eof
	tail := w.end == w.tree.len()
	if tail && !eof {
		return error('replacement must preserve EOF')
	}
	if !tail && eof {
		end--
	}
	shift := end - segment.index - (w.end - w.index)
	mut patches := Packed{}
	mut ancestors := []int{}
	mut cursor := 0
	for cursor < w.index {
		entry := w.tree.entry(cursor)
		next := cursor + entry.next
		if next <= w.index {
			cursor = next
			continue
		}
		ancestors << cursor
		patch := NativeEntry{
			...entry
			width: entry.width + width
			next:  entry.next + shift
		}
		patches.append(patch)
		cursor++
	}
	mut segments := []Segment{}
	mut start := 0
	for slot, ancestor in ancestors {
		w.tree.append_range(start, ancestor, mut segments)
		patch := Segment{patches, slot, slot + 1, 0}
		patch.append(mut segments)
		start = ancestor + 1
	}
	w.tree.append_range(start, w.index, mut segments)
	segment.tree.append_range(segment.index, end, mut segments)
	w.tree.append_range(w.end, w.tree.len(), mut segments)
	return Tree.compact(mut segments, source)
}

fn (w Walk) same_entries(other Walk) bool {
	count := w.end - w.index
	return count == other.end - other.index && w.common(other, false) == count
}

fn (w Walk) common(other Walk, identity bool) int {
	count := int_min(w.end - w.index, other.end - other.index)
	mut cursor := 0
	for cursor < count {
		a := w.tree.chunk(w.index + cursor)
		b := other.tree.chunk(other.index + cursor)
		available := int_min(a.end - a.begin, b.end - b.begin)
		size := int_min(count - cursor, available)
		if identity && !a.shared(b) { break }
		if !identity && !a.same(b, size) { break }
		cursor += size
	}
	return cursor
}

pub enum Count {
	nodes
	identifiers
}

pub fn (w Walk) count(kind Count, control Control) int {
	mut count, mut index := 0, w.index
	for step := 0; index < w.end; step++ {
		if control.checkpoint(step) { break }
		entry := w.tree.entry(index)
		count += match kind {
			.nodes { int(entry.kind != .token) }
			.identifiers { int(entry.token == .identifier) }
		}
		index += if w.deep { 1 } else { entry.next }
	}
	return count
}

pub fn Walk.single(node Element) Walk {
	return Walk{node.tree, node.limit, false, node.index, node.start}
}

pub fn (mut w Walk) skip_children(node Element) {
	assert voidptr(node.tree) == voidptr(w.tree)
	assert node.limit <= w.end
	w.index = node.limit
	w.offset = node.end
}

pub fn (mut w Walk) skip_before(offset int) {
	for w.index < w.end {
		if w.offset >= offset {
			return
		}
		entry := w.tree.entry(w.index)
		end := w.offset + entry.width
		if end <= offset {
			w.index += entry.next
			w.offset = end
			continue
		}
		leaf := entry.kind in [.token, .unparsed_body]
		if !w.deep || leaf {
			return
		}
		w.index++
	}
}

pub fn (mut w Walk) overlapping(start int, end int, control Control) ?Element {
	for skipped := 0; ; skipped++ {
		node := w.next()?
		if node.start >= end { return none }
		if node.end > start { return node }
		if control.checkpoint(skipped) { return none }
		w.skip_children(node)
	}
	return none
}

pub fn (mut w Walk) enclosing(start int, end int) ?Element {
	for {
		node := w.next()?
		if start < node.start || start >= node.end || end > node.end {
			continue
		}
		w = node.children()
		return node
	}
	return none
}

pub fn (mut w Walk) seek(kind Kind) ?Element {
	mut node := w.next()?
	for node.kind != kind {
		node = w.next()?
	}
	return node
}

pub fn (mut w Walk) node() ?Element {
	mut node := w.next()?
	for node.kind == .token {
		node = w.next()?
	}
	return node
}

pub fn (w Walk) only_node() ?Element {
	mut found := ?Element(none)
	mut walk := w
	for node in walk {
		if node.kind == .token { continue }
		if found != none { return none }
		found = node
	}
	return found
}

pub fn (mut w Walk) token() ?Element {
	for {
		node := w.next()?
		if node.is_significant_token() { return node }
	}
}

pub fn (mut w Walk) next() ?Element {
	if w.index >= w.end {
		return none
	}
	entry := w.tree.entry(w.index)
	element := Element{
		tree:  w.tree
		index: w.index
		limit: w.index + entry.next
		kind:  entry.kind
		token: entry.token
		start: w.offset
		end:   w.offset + entry.width
	}
	if !w.deep {
		w.index += entry.next
		w.offset = element.end
		return element
	}
	w.index++
	if element.kind in [.token, .unparsed_body] {
		w.offset = element.end
	}
	return element
}
