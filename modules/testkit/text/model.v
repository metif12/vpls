module text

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
		column := same_line && current.character < position.character
		precedes := before || column
		low = if precedes { middle + 1 } else { low }
		high = if precedes { high } else { middle }
	}
	if low == c.len || c[low].position != position {
		return error('position is not a scalar boundary')
	}
	return c[low].offset
}

fn (points Coordinates) verify(snapshot &Snapshot, encoding Encoding) ! {
	for point in points {
		offset := snapshot.offset(point.position, encoding)!
		position := snapshot.position(point.offset, encoding)!
		assert offset == point.offset
		assert position == point.position
	}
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
		points := Coordinates(m.boundaries(encoding))
		points.verify(snapshot, encoding)!
	}
}

pub fn line_offsets(snapshot &Snapshot) ![]int {
	mut rows := []int{}
	mut offset := 0
	for offset <= snapshot.content.len {
		rows << offset
		offset = snapshot.next_line(offset)!
	}
	return rows
}
