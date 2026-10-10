module syntax

type Block = []Entry

struct Segment {
	block  Block
	begin  int
	end    int
	offset int
}

fn Tree.from(entries []Entry, source string) &Tree {
	block := Block(entries)
	segment := Segment{block, 0, entries.len, 0}
	return &Tree{segment, [], source}
}

fn (t &Tree) len() int {
	end := t.primary.offset + t.primary.end - t.primary.begin
	if t.tail.len == 0 { return end }
	last := t.tail[t.tail.len - 1]
	return int_max(end, last.offset + last.end - last.begin)
}

fn (t &Tree) segment(index int) int {
	mut start := 0
	mut end := t.tail.len
	for start + 1 < end {
		middle := start + (end - start) / 2
		preceding := t.tail[middle].offset <= index
		start = if preceding { middle } else { start }
		end = if preceding { end } else { middle }
	}
	return start
}

@[inline]
fn (t &Tree) entry(index int) Entry {
	relative := index - t.primary.offset
	length := t.primary.end - t.primary.begin
	if u64(relative) < u64(length) {
		return t.primary.block[t.primary.begin + relative]
	}
	segment := t.tail[t.segment(index)]
	return segment.block[segment.begin + index - segment.offset]
}

fn (s Segment) append(mut segments []Segment) {
	if s.begin == s.end { return }
	if segments.len == 0 {
		segments << Segment{ ...s, offset: 0 }
		return
	}
	last := segments[segments.len - 1]
	if last.block.data == s.block.data && last.end == s.begin {
		segments[segments.len - 1] = Segment{ ...last, end: s.end }
		return
	}
	offset := last.offset + last.end - last.begin
	segments << Segment{ ...s, offset: offset }
}

fn (s Segment) slice(start int, end int, mut segments []Segment) {
	base := s.begin - s.offset
	begin := int_max(s.begin, start + base)
	limit := int_min(s.end, end + base)
	if begin >= limit { return }
	part := Segment{ ...s, begin: begin, end: limit }
	part.append(mut segments)
}

fn (t &Tree) append_range(start int, end int, mut segments []Segment) {
	if start == end { return }
	mut slot := t.segment(start)
	mut inserted := false
	for slot < t.tail.len {
		segment := t.tail[slot]
		if !inserted && t.primary.offset < segment.offset {
			t.primary.slice(start, end, mut segments)
			inserted = true
		}
		if segment.offset >= end { break }
		segment.slice(start, end, mut segments)
		slot++
	}
	if !inserted { t.primary.slice(start, end, mut segments) }
}

fn Tree.compact(mut segments []Segment, source string) &Tree {
	mut blocks := map[voidptr]bool{}
	mut retained := 0
	mut live := 0
	mut primary := 0
	for slot, segment in segments {
		length := segment.end - segment.begin
		live += length
		largest := segments[primary]
		if length > largest.end - largest.begin { primary = slot }
		if segment.block.data in blocks { continue }
		blocks[segment.block.data] = true
		retained += segment.block.cap
	}
	metadata := segments.cap * int(sizeof(Segment))
	if retained <= live * 2 && metadata <= live * int(sizeof(Entry)) {
		selected := segments[primary]
		segments.delete(primary)
		return &Tree{selected, segments, source}
	}
	mut entries := []Entry{cap: live}
	for segment in segments {
		entries << segment.block[segment.begin..segment.end]
	}
	return Tree.from(entries, source)
}
