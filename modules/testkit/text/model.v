module text

import modules.sequence { partition_point }
import modules.text { Encoding, Position, Snapshot }

pub struct Boundary {
pub:
	offset   int
	position Position
}

pub type Coordinates = []Boundary

pub fn (c Coordinates) offset(position Position) !int {
	before := fn (point Boundary, target Position) bool {
		return point.position < target
	}
	slot := partition_point(c, position, before)
	if slot == c.len || c[slot].position != position {
		return error('position is not a scalar boundary')
	}
	return c[slot].offset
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

pub fn TextModel.lines(snapshot &Snapshot) ![]int {
	mut rows := []int{}
	mut offset := 0
	for offset <= snapshot.content.len {
		rows << offset
		offset = snapshot.next_line(offset)!
	}
	return rows
}

pub fn (m TextModel) boundaries(encoding Encoding) Coordinates {
	mut boundaries := Coordinates{ len: 1, cap: m.content.len + 1 }
	mut offset := 0
	mut line := 0
	mut character := 0
	utf8 := encoding == .utf8
	utf16 := encoding == .utf16
	for scalar in m.content.runes_iterator() {
		bytes := scalar.length_in_bytes()
		offset += bytes
		next := m.content[offset] or { u8(0) }
		if scalar == `\r` && next == `\n` { continue }
		newline := scalar in [`\r`, `\n`]
		units := if utf8 { bytes } else { 1 + int(utf16 && bytes == 4) }
		line += int(newline)
		character = if newline { 0 } else { character + units }
		boundaries << Boundary{offset, Position{line, character}}
	}
	return boundaries
}

pub fn (m TextModel) verify(snapshot &Snapshot) ! {
	assert snapshot.content == m.content
	for encoding in [Encoding.utf8, .utf16, .utf32]! {
		points := m.boundaries(encoding)
		points.verify(snapshot, encoding)!
	}
}
