module text

@[noinit]
pub struct PositionCursor {
	text     &Snapshot
	encoding Encoding
mut:
	offset   int
	position Position
}

pub fn (s &Snapshot) cursor(encoding Encoding) PositionCursor {
	return PositionCursor{ text: s, encoding: encoding }
}

pub fn (mut c PositionCursor) advance(offset int) !Position {
	if offset < c.offset {
		return error('position cursor cannot move backwards')
	}
	c.text.boundary(offset)!
	same_line := offset <= c.text.line_end(c.position.line)
	origin := if same_line {
		c.position
	} else {
		c.text.position(offset, c.encoding)!
	}
	mut next := if same_line { c.offset } else { offset }
	mut column := origin.character
	for next < offset {
		bytes, units := c.encoding.width(c.text.content[next])
		next += bytes
		column += units
	}
	c.offset = next
	c.position = Position{origin.line, column}
	return c.position
}
