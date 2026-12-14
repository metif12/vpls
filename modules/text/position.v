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

fn (s PositionCursor) at(offset int) !PositionCursor {
	if offset == s.offset { return s }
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
	mut end := s.line_end
	if next.line != s.position.line { end = s.source.line_end(next.line) }
	return PositionCursor{s.source, s.encoding, offset, next, end}
}

pub fn (mut c PositionCursor) advance(offset int) !Position {
	c = c.at(offset)!
	return c.position
}

pub fn (mut c PositionCursor) range(start int, end int) !Range {
	if start < c.offset { return error('position scan went backwards') }
	return c.range_at(start, end)
}

pub fn (mut c PositionCursor) range_at(start int, end int) !Range {
	from := if start < c.offset { c.source.cursor(c.encoding) } else { c }
	first := from.at(start)!
	c = first.at(end)!
	return Range{first.position, c.position}
}

pub fn (mut c PositionCursor) segment(start int, end int) !(?Range, int) {
	source := c.source
	if start < 0 || end < start || end > source.content.len {
		return error('invalid source range')
	}
	if start == end { return none, end }
	first := c.at(start + int(source.inside_crlf(start)))!
	stop := int_min(end, first.line_end)
	c = first.at(stop)!
	line := first.position.line
	next := if stop == end { end } else { source.line(line + 1) }
	if first.position == c.position { return none, next }
	return Range{first.position, c.position}, next
}
