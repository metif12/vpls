module textmodel

import modules.text { Encoding, Position, Snapshot }

pub struct Boundary {
pub:
	offset   int
	position Position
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
	for i, scalar in runes {
		bytes := scalar.str().len
		offset += bytes
		if scalar == `\r` && i + 1 < runes.len && runes[i + 1] == `\n` {
			continue
		}
		if scalar in [`\r`, `\n`] {
			line++
			character = 0
		} else {
			character += match encoding {
				.utf8 { bytes }
				.utf16 {
					if scalar > 0xffff { 2 } else { 1 }
				}
				.utf32 { 1 }
			}
		}
		boundaries << Boundary{offset, Position{line, character}}
	}
	return boundaries
}

pub fn (m TextModel) verify(snapshot &Snapshot) ! {
	assert snapshot.content == m.content
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		boundaries := m.boundaries(encoding)
		for boundary in boundaries {
			assert snapshot.offset(boundary.position, encoding)! == boundary.offset
			assert snapshot.position(boundary.offset, encoding)! == boundary.position
		}
		assert snapshot.line_count() == boundaries.last().position.line + 1
	}
}
