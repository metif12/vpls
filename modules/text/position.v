module text

pub enum Encoding {
	utf8   @[json: 'utf-8']
	utf16  @[json: 'utf-16']
	utf32  @[json: 'utf-32']
}

@[direct_array_access]
pub fn (e Encoding) count(content string) int {
	if e == .utf8 || content.is_pure_ascii() { return content.len }
	mut units := 0
	for byte in content {
		units += int(byte & 0xc0 != 0x80)
		units += int(e == .utf16 && byte >= 0xf0)
	}
	return units
}

pub struct Position {
pub:
	line      int
	character int
}

pub fn (a Position) < (b Position) bool {
	if a.line != b.line { return a.line < b.line }
	return a.character < b.character
}

pub struct Range {
pub:
	start Position
	end   Position
}

pub struct Edit {
pub:
	range ?Range
	text  string
}

@[noinit]
pub struct PositionCursor {
	source   &Snapshot
	encoding Encoding
mut:
	offset   int
	position Position
	line_end int
}

pub fn (mut s PositionCursor) advance(offset int) !Position {
	if offset < s.offset { return error('position scan went backwards') }
	mut origin := s.position
	mut start := s.offset
	if offset > s.line_end {
		next := origin.line + 1
		near := offset < s.source.line(next + 1)
		row := if near { next } else { s.source.line_at(offset) }
		origin = Position{ line: row }
		start = s.source.line(row)
	}
	next := s.source.advance(origin, start, offset, s.encoding)!
	if next.line != s.position.line {
		s.line_end = s.source.line_end(next.line)
	}
	s.position = next
	s.offset = offset
	return s.position
}

pub fn (mut c PositionCursor) range(start int, end int) !Range {
	before := c
	first := c.advance(start)!
	last := c.advance(end) or {
		c = before
		return err
	}
	return Range{first, last}
}

pub fn (mut c PositionCursor) range_at(start int, end int) !Range {
	if start >= c.offset { return c.range(start, end) }
	mut scan := c.source.cursor(c.encoding)
	range := scan.range(start, end)!
	c = scan
	return range
}

pub fn (mut c PositionCursor) segment(start int, end int) !(?Range, int) {
	source := c.source
	if start < 0 || end < start || end > source.content.len {
		return error('invalid source range')
	}
	if start == end { return none, end }
	mut cursor := c
	first := cursor.advance(start + int(source.inside_crlf(start)))!
	stop := int_min(end, cursor.line_end)
	last := cursor.advance(stop)!
	c = cursor
	next := if stop == end { end } else { source.line(first.line + 1) }
	if first == last { return none, next }
	return Range{first, last}, next
}
