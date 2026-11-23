module text

import math.bits
import modules.sequence { coalesce }

const piece_copy_bytes = 4096

struct Piece {
	source &Snapshot
	first  int
	last   int
}

fn (p Piece) content() string {
	start, end := p.source.line(p.first), p.source.line(p.last)
	return p.source.content.substr_unsafe(start, end)
}

fn (p Piece) join(next Piece) (Piece, bool) {
	if voidptr(p.source) == voidptr(next.source) && p.last == next.first {
		return Piece{p.source, p.first, next.last}, true
	}
	left, right := p.content(), next.content()
	if left.len + right.len > piece_copy_bytes { return next, false }
	if bits.len_64(u64(left.len)) != bits.len_64(u64(right.len)) {
		return next, false
	}
	source := Source{left + right}.indexed()
	rows := p.last - p.first + next.last - next.first
	return Piece{source, 0, rows}, true
}

type PieceText = []Piece

fn (t PieceText) point(position Position, encoding Encoding) !EditPoint {
	if position.line < 0 || position.character < 0 {
		return error('negative text position')
	}
	mut row := position.line
	for slot, part in t {
		count := part.last - part.first
		if row >= count {
			row -= count
			continue
		}
		original := Position{part.first + row, position.character}
		byte := part.source.offset(original, encoding)!
		return EditPoint{slot, original.line, byte}
	}
	last := t[t.len - 1]
	return EditPoint{t.len - 1, last.last - 1, last.source.line(last.last)}
}

fn (t PieceText) matches(content string, start EditPoint, end EditPoint) bool {
	mut consumed := 0
	for slot in start.slot .. end.slot + 1 {
		part := t[slot]
		mut from := start.byte
		mut to := end.byte
		if slot != start.slot { from = part.source.line(part.first) }
		if slot != end.slot { to = part.source.line(part.last) }
		next := consumed + to - from
		if next > content.len { return false }
		bytes := part.source.content.substr_unsafe(from, to)
		expected := content.substr_unsafe(consumed, next)
		if bytes != expected { return false }
		consumed = next
	}
	return consumed == content.len
}

fn (t PieceText) prefix(start EditPoint) EditPoint {
	part := t[start.slot]
	if start.byte != part.source.line(start.row) { return start }
	slot := start.slot - int(start.row == part.first)
	if slot < 0 { return start }
	prior := t[slot]
	row := if slot == start.slot { start.row } else { prior.last }
	end := prior.source.line(row)
	if end == 0 || prior.source.content[end - 1] != `\r` { return start }
	return EditPoint{slot, row - 1, end}
}

fn (t PieceText) replace(from EditPoint, end EditPoint, content string) EditBuffer {
	start := t.prefix(from)
	left, right := t[start.slot], t[end.slot]
	line := left.source.line(start.row)
	prefix := left.source.content.substr_unsafe(line, start.byte)
	after := right.source.line(end.row + 1)
	suffix := right.source.content.substr_unsafe(end.byte, after)
	joined := if prefix.len + suffix.len == 0 {
		content
	} else {
		prefix + content + suffix
	}
	text := Source{joined}.indexed()
	tail := end.row + 1 < right.last || end.slot + 1 < t.len
	count := text.line_count() - int(tail)
	mut parts := PieceText{ cap: t.len + 2 }
	parts << t[..start.slot]
	if left.first < start.row {
		parts << Piece{left.source, left.first, start.row}
	}
	if count > 0 {
		piece := Piece{text, 0, count}
		parts << coalesce(mut parts, piece, Piece.join)
	}
	if end.row + 1 < right.last {
		piece := Piece{right.source, end.row + 1, right.last}
		parts << coalesce(mut parts, piece, Piece.join)
	}
	for part in t[end.slot + 1..] {
		parts << coalesce(mut parts, part, Piece.join)
	}
	return parts.bounded()
}

fn (t PieceText) bounded() EditBuffer {
	base := t[0].source
	mut retained := base.retained_bytes()
	mut live := 0
	for part in t {
		live += part.content().len + (part.last - part.first) * int(sizeof(int))
		owner := part.source
		if voidptr(owner) == voidptr(base) { continue }
		retained += owner.retained_bytes()
	}
	metadata := t.cap * int(sizeof(Piece))
	if retained <= int_max(live * 2, piece_copy_bytes)
		&& metadata <= int_max(live, piece_copy_bytes) {
		return EditBuffer(t)
	}
	return EditBuffer(t.publish())
}

fn (t PieceText) publish() &Snapshot {
	mut count := 0
	for part in t { count += part.last - part.first }
	first := t[0]
	stable := if first.first == 0 { first.last } else { 0 }
	prefix := first.source.shared_prefix(stable)
	mut rows := []int{len: count - prefix.len}
	mut offset, mut row := 0, 0
	mut fragments := []string{cap: t.len}
	for part in t {
		bytes := part.content()
		start := part.first + int_max(0, prefix.len - row)
		delta := offset - part.source.line(part.first)
		target := int_max(0, row - prefix.len)
		part.source.copy_starts(mut rows[target..], start, part.last, delta)
		fragments << bytes
		row += part.last - part.first
		offset += bytes.len
	}
	return &Snapshot{Source{fragments.join('')}, rows, prefix}
}

struct EditPoint {
	slot int
	row  int
	byte int
}

pub type EditBuffer = &Snapshot | PieceText

pub fn (mut b EditBuffer) snapshot() &Snapshot {
	if b is &Snapshot { return b }
	snapshot := (b as PieceText).publish()
	b = EditBuffer(snapshot)
	return snapshot
}

pub fn (b EditBuffer) apply(edits []Edit, encoding Encoding) !EditBuffer {
	mut next := b
	for edit in edits { next = next.edit(edit, encoding)! }
	return next
}

fn (b EditBuffer) edit(edit Edit, encoding Encoding) !EditBuffer {
	range := edit.range or { return b.replace(edit.text) }
	if range.end.compare(range.start) < 0 {
		return error('reversed edit range')
	}
	if !Source.valid_utf8(edit.text) {
		return error('replacement must be valid UTF-8')
	}
	parts := match b {
		PieceText { b }
		&Snapshot { PieceText([Piece{b, 0, b.line_count()}]) }
	}
	start := parts.point(range.start, encoding)!
	end := parts.point(range.end, encoding)!
	if parts.matches(edit.text, start, end) { return b }
	return parts.replace(start, end, edit.text)
}

fn (b EditBuffer) replace(content string) !EditBuffer {
	if b is &Snapshot {
		if b.content == content { return EditBuffer(b) }
		return EditBuffer(b.replaced(content)!)
	}
	parts := b as PieceText
	first, last := parts[0], parts[parts.len - 1]
	start := EditPoint{0, first.first, first.source.line(first.first)}
	end := EditPoint{parts.len - 1, last.last - 1, last.source.line(last.last)}
	if parts.matches(content, start, end) { return b }
	return EditBuffer(Snapshot.new(content)!)
}
