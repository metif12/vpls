module text

import encoding.utf8
import modules.sequence { partition_point }

@[noinit]
pub struct Source {
pub:
	content string
}

fn (s Source) lines(mut rows []int) {
	rows.clear()
	content := s.content
	if content.len >= piece_copy_bytes && rows.cap == 0 {
		mut count := 1
		for byte in content { count += int(byte == `\n`) }
		rows.ensure_cap(count)
	}
	rows << 0
	if content.index_u8(`\r`) >= 0 {
		s.mixed_lines(mut rows)
		return
	}
	mut start := 0
	for {
		tail := content.substr_unsafe(start, content.len)
		newline := tail.index_u8(`\n`)
		if newline < 0 { return }
		start += newline + 1
		rows << start
	}
}

fn (s Source) mixed_lines(mut rows []int) {
	content := s.content
	for offset, byte in content {
		if byte == `\n` { rows << offset + 1 }
		if byte != `\r` { continue }
		if offset + 1 == content.len || content[offset + 1] != `\n` {
			rows << offset + 1
		}
	}
}

@[inline]
pub fn Source.new(content string) !Source {
	if !Source.valid_utf8(content) {
		return error('text must be valid UTF-8')
	}
	return Source{content}
}

@[direct_array_access]
fn Source.valid_utf8(content string) bool {
	mut start := 0
	for start < content.len {
		size := int_min(4096, content.len - start)
		end := Source.scalar_end(content, start + size)
		mut high := u8(0)
		for offset in start .. end { high |= content[offset] }
		part := content.substr_unsafe(start, end)
		if high >= 0x80 && !utf8.validate_str(part) {
			return false
		}
		start = end
	}
	return true
}

fn Source.scalar_end(content string, offset int) int {
	mut end := offset
	for end < content.len {
		if content[end] & 0xc0 != 0x80 { break }
		end++
	}
	return end
}

fn Source.boundary(content string, offset int) ! {
	if offset < 0 || offset > content.len {
		return error('byte offset outside text')
	}
	if offset < content.len && content[offset] & 0xc0 == 0x80 {
		return error('byte offset splits a Unicode scalar')
	}
}

pub fn (s Source) indexed() &Snapshot {
	mut rows := []int{}
	s.lines(mut rows)
	return &Snapshot{s, rows, []}
}

fn (s Source) advance(origin Position, start int, offset int, encoding Encoding) !Position {
	Source.boundary(s.content, offset)!
	content := s.content
	inside := offset > 0 && offset < content.len && content[offset] == `\n`
	if inside && content[offset - 1] == `\r` {
		return error('offset splits a line ending')
	}
	span := content.substr_unsafe(start, offset)
	return Position{origin.line, origin.character + encoding.count(span)}
}

pub struct LineIndex {
mut:
	file Snapshot = Snapshot{Source{''}, [0], []}
}

pub fn (mut l LineIndex) reset(source Source) {
	source.lines(mut l.file.suffix)
	l.file = Snapshot{source, l.file.suffix, []}
}

pub fn (l &LineIndex) range(start int, end int, encoding Encoding) !Range {
	return l.file.range(start, end, encoding)
}

@[heap; noinit]
pub struct Snapshot {
	Source
mut:
	suffix []int @[required]
	prefix []int
}

pub fn Snapshot.new(content string) !&Snapshot {
	return Source.new(content)!.indexed()
}

fn (s &Snapshot) replaced(content string) !&Snapshot {
	change := Change.between(s.content, content)
	mut at := change.start
	for at > 0 && at < s.content.len {
		if s.content[at] & 0xc0 != 0x80 { break }
		at--
	}
	before := Source.scalar_end(s.content, change.before)
	delta := content.len - s.content.len
	inserted := content.substr_unsafe(at, before + delta)
	if !Source.valid_utf8(inserted) { return error('text must be valid UTF-8') }
	source := Source{content}
	removed := s.content.substr_unsafe(at, before)
	line_edit := removed.contains_any('\r\n') || inserted.contains_any('\r\n')
	if delta == 0 && !line_edit {
		return &Snapshot{source, s.suffix, s.prefix}
	}
	first := s.line_at(int_max(0, at - 1))
	last := s.line_at(before) + 1
	start := s.line(first)
	end := s.line(last)
	piece := content.substr_unsafe(start, end + delta)
	mut middle := []int{}
	Source{piece}.lines(mut middle)
	count := middle.len - int(last < s.line_count())
	prefix := s.shared_prefix(first)
	mut rows := []int{len: first + count + s.line_count() - last - prefix.len}
	s.copy_starts(mut rows, prefix.len, first, 0)
	at_row := first - prefix.len
	for i, row in middle[..count] { rows[at_row + i] = start + row }
	s.copy_starts(mut rows[at_row + count..], last, s.line_count(), delta)
	return &Snapshot{source, rows, prefix}
}

fn (s &Snapshot) line_count() int {
	return s.prefix.len + s.suffix.len
}

fn (s &Snapshot) shared_prefix(count int) []int {
	length := s.prefix.len
	if length == 0 {
		if count == 0 || count < s.suffix.cap - count {
			return []
		}
		return s.suffix[..count]
	}
	if count < length || count - length > length { return [] }
	return s.prefix
}

fn (s &Snapshot) retained_bytes() int {
	rows := 2 * s.prefix.len + s.suffix.cap
	return s.content.len + rows * int(sizeof(int))
}

fn (s &Snapshot) copy_starts(mut out []int, first int, last int, delta int) {
	if first == last { return }
	if delta == 0 && first >= s.prefix.len {
		start := first - s.prefix.len
		copy(mut out, s.suffix[start..start + last - first])
		return
	}
	for i in first .. last { out[i - first] = s.line(i) + delta }
}

fn (s &Snapshot) line_at(offset int) int {
	before := fn (start int, limit int) bool { return start <= limit }
	if s.prefix.len > 0 && (s.suffix.len == 0 || offset < s.suffix[0]) {
		return partition_point(s.prefix, offset, before) - 1
	}
	return s.prefix.len + partition_point(s.suffix, offset, before) - 1
}

pub struct Line {
pub:
	start int
	end   int
	next  int
}

pub fn (s &Snapshot) line_containing(offset int) ?Line {
	if offset < 0 || offset > s.content.len { return none }
	row := s.line_at(offset)
	return Line{s.line(row), s.line_end(row), s.line(row + 1)}
}

pub fn (s &Snapshot) next_line(start int) !int {
	Source.boundary(s.content, start)!
	next := s.line_at(start) + 1
	return if next < s.line_count() { s.line(next) } else { max_int }
}

fn (s &Snapshot) line(row int) int {
	if row < s.prefix.len { return s.prefix[row] }
	return s.suffix[row - s.prefix.len] or { s.content.len }
}

fn (s &Snapshot) line_end(row int) int {
	start := s.line(row)
	mut end := s.line(row + 1)
	if end > start && s.content[end - 1] == `\n` { end-- }
	if end > start && s.content[end - 1] == `\r` { end-- }
	return end
}

pub fn (s &Snapshot) offset(position Position, encoding Encoding) !int {
	if position.line < 0 || position.character < 0 {
		return error('negative text position')
	}
	if position.line >= s.line_count() { return s.content.len }
	content := s.content
	line := s.line(position.line)
	end := s.line_end(position.line)
	if encoding == .utf8 {
		offset := line + int_min(position.character, end - line)
		Source.boundary(content, offset)!
		return offset
	}
	mut units := 0
	mut offset := line
	for offset < end && units < position.character {
		byte := content[offset]
		offset += 1 + int(byte >= 0xc0) + int(byte >= 0xe0) + int(byte >= 0xf0)
		units += 1 + int(encoding == .utf16 && byte >= 0xf0)
	}
	if units > position.character {
		return error('position splits a Unicode scalar')
	}
	return offset
}

pub fn (s &Snapshot) position(offset int, encoding Encoding) !Position {
	row := s.line_at(offset)
	if row < 0 { return error('byte offset outside text') }
	return s.advance(Position{ line: row }, s.line(row), offset, encoding)
}

pub fn (s &Snapshot) range(start int, end int, encoding Encoding) !Range {
	if start > end { return error('reversed source range') }
	first := s.position(start, encoding)!
	if end >= s.line(first.line + 1) {
		return Range{first, s.position(end, encoding)!}
	}
	return Range{first, s.advance(first, start, end, encoding)!}
}

pub fn (s &Snapshot) cursor(encoding Encoding) PositionCursor {
	end := s.line_end(0)
	return PositionCursor{ source: s, encoding: encoding, line_end: end }
}
