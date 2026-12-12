module syntax

import modules.lexer

@[noinit]
pub struct Marker {
	index int @[required]
	start int @[required]
}

@[noinit]
pub struct Completed {
	marker Marker @[required]
pub:
	kind Kind
}

pub enum TreeOutput {
	record
	discard
}

pub struct Builder {
mut:
	output  TreeOutput
	entries Packed
	pending []int
	offset  int
	open    int
}

pub fn (mut b Builder) reserve(capacity int) {
	if b.output == .discard { return }
	if b.entries.entries.cap == 0 {
		b.entries.entries = []u64{cap: capacity}
		return
	}
	b.entries.entries.ensure_cap(capacity)
}

pub fn (b &Builder) capacity() uint {
	return b.entries.capacity() + uint(b.pending.cap) * sizeof(int)
}

pub fn (mut b Builder) reset(output TreeOutput) {
	b.output = output
	b.entries.entries.clear()
	b.entries.overflow.clear()
	b.pending.clear()
	b.offset = 0
	b.open = 0
}

pub fn (mut b Builder) start() Marker {
	b.open++
	return Marker{b.entries.entries.len, b.offset}
}

pub fn (mut b Builder) complete(marker Marker, kind Kind) Completed {
	b.open--
	if b.output == .record {
		count := b.entries.entries.len - marker.index + 1
		entry := NativeEntry{kind, .eof, b.offset - marker.start, count}
		b.entries.append(entry)
	}
	return Completed{marker, kind}
}

pub fn (mut b Builder) precede(left Completed) Marker {
	b.open++
	return left.marker
}

pub fn (mut b Builder) token(kind lexer.Kind, width int) {
	if b.output == .discard { return }
	b.offset += width
	b.entries.append(NativeEntry{.token, kind, width, 1})
}

@[noinit]
pub struct BodyMark {
	offset   int
	entries  int
	overflow int
}

pub fn (b &Builder) mark_body() BodyMark {
	packed := b.entries
	return BodyMark{b.offset, packed.entries.len, packed.overflow.len}
}

pub fn (mut b Builder) elide(body BodyMark) {
	width := b.offset - body.offset
	b.entries.entries.trim(body.entries)
	b.entries.overflow.trim(body.overflow)
	b.offset = body.offset
	b.unparsed_body(width)
}

pub fn (mut b Builder) unparsed_body(width int) {
	if width == 0 || b.output == .discard { return }
	b.offset += width
	b.entries.append(NativeEntry{.unparsed_body, .eof, width, 1})
}

pub fn (mut b Builder) build(source string) !&Tree {
	length := b.entries.entries.len
	if length == 0 || b.open != 0 || b.offset != source.len {
		return error('unbalanced tree or source width')
	}
	root := b.entries.at(length - 1)
	if root.kind != .root || root.next != length {
		return error('expected one complete root')
	}
	mut tree := Packed{
		entries:  []u64{len: length}
		overflow: b.entries.overflow.clone()
	}
	b.pending.clear()
	mut end := length
	mut remaining := source.len
	mut seen_leaf := false
	for index := length - 1; index >= 0; index-- {
		entry := b.entries.at(index)
		slot := end - entry.next
		mut start := 0
		if b.pending.len > 0 { start = b.pending.last() + 1 }
		outside := entry.width < 0 || entry.width > remaining
		if entry.next < 1 || slot < start || outside {
			return error('overlapping syntax nodes')
		}
		tree.entries[slot] = b.entries.entries[index]
		unparsed := entry.kind == .unparsed_body
		if unparsed && (start == 0 || tree.at(start - 1).kind != .block) {
			return error('unparsed body outside block')
		}
		leaf := unparsed || entry.kind == .token
		last := entry.kind == .token && entry.token == .eof
		valid := last == !seen_leaf && last == (entry.width == 0)
		if leaf && (entry.next != 1 || !valid) {
			return error('invalid syntax leaf')
		}
		if leaf {
			seen_leaf = true
			remaining -= entry.width
		}
		if entry.next > 1 && entry.kind == .missing {
			return error('missing node has children')
		}
		if entry.next > 1 {
			b.pending << slot
			continue
		}
		end = slot
		for b.pending.len > 0 && end == b.pending.last() + 1 {
			end = b.pending.pop()
		}
	}
	if !seen_leaf || remaining != 0 || end != 0 {
		return error('incomplete tree')
	}
	return Tree.from(tree, source)
}
