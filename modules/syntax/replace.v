module syntax

pub fn (w Walk) replace(source string, replacement Element) !&Tree {
	if w.deep || w.index == 0 || w.end > w.tree.len() {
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
	if !tail && eof { end-- }
	shift := end - segment.index - (w.end - w.index)
	mut patches := []Entry{}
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
		patch := Entry{
			kind:  entry.kind
			token: entry.token
			width: entry.width + width
			next:  entry.next + shift
		}
		patches << patch
		cursor++
	}
	block := Block(patches)
	mut segments := []Segment{}
	mut start := 0
	for slot, ancestor in ancestors {
		w.tree.append_range(start, ancestor, mut segments)
		patch := Segment{block, slot, slot + 1, 0}
		patch.append(mut segments)
		start = ancestor + 1
	}
	w.tree.append_range(start, w.index, mut segments)
	segment.tree.append_range(segment.index, end, mut segments)
	w.tree.append_range(w.end, w.tree.len(), mut segments)
	return Tree.compact(mut segments, source)
}
