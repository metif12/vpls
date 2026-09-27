module textmodel

import modules.text { Encoding, Position, Snapshot }

pub struct Boundary {
pub:
	offset   int
	position Position
}

pub type Coordinates = []Boundary

pub fn (c Coordinates) offset(position Position) !int {
	mut low := 0
	mut high := c.len
	for low < high {
		middle := low + (high - low) / 2
		current := c[middle].position
		same_line := current.line == position.line
		before := current.line < position.line
		precedes := before || (same_line && current.character < position.character)
		low = if precedes { middle + 1 } else { low }
		high = if precedes { high } else { middle }
	}
	if low == c.len || c[low].position != position {
		return error('position is not a scalar boundary')
	}
	return c[low].offset
}

pub struct TextModel {
pub:
	content string
}

pub fn (m TextModel) boundaries(encoding Encoding) []Boundary {
	runes := m.content.runes()
	mut boundaries := [Boundary{0, Position{0, 0}}]
	mut offset := 0
	mut line := 0
	mut character := 0
	utf8 := encoding == .utf8
	utf16 := encoding == .utf16
	for i, scalar in runes {
		bytes := scalar.str().len
		offset += bytes
		crlf := scalar == `\n` && i > 0 && runes[i - 1] == `\r`
		newline := scalar in [`\r`, `\n`]
		units := if utf8 { bytes } else { 1 + int(utf16 && scalar > 0xffff) }
		line += int(newline && !crlf)
		character = if newline { 0 } else { character + units }
		boundaries.trim(boundaries.len - int(crlf))
		boundaries << Boundary{offset, Position{line, character}}
	}
	return boundaries
}

pub fn (m TextModel) verify(snapshot &Snapshot) ! {
	assert snapshot.content == m.content
	for encoding in [Encoding.utf8, .utf16, .utf32]! {
		boundaries := m.boundaries(encoding)
		assert boundaries.all(snapshot.offset(it.position, encoding)! == it.offset)
		assert boundaries.all(snapshot.position(it.offset, encoding)! == it.position)
		assert snapshot.line_count() == boundaries.last().position.line + 1
	}
}
