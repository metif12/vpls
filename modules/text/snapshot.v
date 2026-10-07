module text

import encoding.utf8

@[heap; noinit]
pub struct Snapshot {
	index Index
pub:
	content string
}

pub fn Snapshot.new(content string) !&Snapshot {
	if !utf8.validate_str(content) {
		return error('text must be valid UTF-8')
	}
	mut index := Index{}
	index.scan(content, 0, content.len, true)
	return &Snapshot{index, content}
}

pub fn (s &Snapshot) is_multiline(start int, end int) !bool {
	s.boundary(start)!
	s.boundary(end)!
	if start > end {
		return error('reversed byte range')
	}
	after := s.index.line_at(start) + 1
	return after < s.index.lines.len && end >= s.index.lines[after].start
}

pub fn (s &Snapshot) offset(position Position, encoding Encoding) !int {
	if position.line < 0 || position.character < 0 {
		return error('negative text position')
	}
	if position.line >= s.index.lines.len {
		return s.content.len
	}
	line := s.index.lines[position.line]
	end := s.line_end(position.line)
	if encoding == .utf8 {
		offset := line.start + int_min(position.character, end - line.start)
		s.boundary(offset)!
		return offset
	}
	mut units := int_min(position.character, line.ascii_prefix)
	mut offset := line.start + units
	for offset < end && units < position.character {
		bytes, width := encoding.width(s.content[offset])
		offset += bytes
		units += width
	}
	if units > position.character {
		return error('position splits a Unicode scalar')
	}
	return offset
}

pub fn (s &Snapshot) position(offset int, encoding Encoding) !Position {
	s.boundary(offset)!
	row := s.index.line_at(offset)
	line := s.index.lines[row]
	if offset > s.line_end(row) {
		return error('offset splits a line ending')
	}
	if encoding == .utf8 {
		return Position{row, offset - line.start}
	}
	mut units := int_min(offset - line.start, line.ascii_prefix)
	mut cursor := line.start + units
	for cursor < offset {
		bytes, width := encoding.width(s.content[cursor])
		cursor += bytes
		units += width
	}
	return Position{row, units}
}

fn (s &Snapshot) line_end(row int) int {
	if row + 1 == s.index.lines.len {
		return s.content.len
	}
	mut end := s.index.lines[row + 1].start - 1
	if s.content[end] == `\n` && end > 0 && s.content[end - 1] == `\r` {
		end--
	}
	return end
}

fn (s &Snapshot) boundary(offset int) ! {
	if offset < 0 || offset > s.content.len {
		return error('byte offset outside text')
	}
	if offset < s.content.len && s.content[offset] & 0xc0 == 0x80 {
		return error('byte offset splits a Unicode scalar')
	}
}

pub fn (s &Snapshot) storage_bytes() int {
	lines := s.index.lines.cap * int(sizeof(Line))
	return int(sizeof(Snapshot)) + s.content.len + 1 + lines
}
