module text

import modules.text { Encoding, Position }

fn test_coordinate_lookup_uses_both_line_and_character() {
	model := TextModel{'ab😀\r\n中'}
	encodings := [Encoding.utf8, Encoding.utf16, Encoding.utf32]!
	for encoding in encodings {
		boundaries := model.boundaries(encoding)
		coordinates := Coordinates(boundaries)
		assert boundaries.all(coordinates.offset(it.position)! == it.offset)
	}
	coordinates := Coordinates(model.boundaries(.utf16))
	assert coordinates.offset(Position{0, 0})! == 0
	assert coordinates.offset(Position{0, 1})! == 1
	assert coordinates.offset(Position{1, 0})! == 8
	for position in [Position{-1, 0}, Position{0, 3}, Position{2, 0}] {
		coordinates.offset(position) or { continue }
		assert false
	}
}

fn test_crlf_coalescing_preserves_adjacent_line_breaks() {
	cases := {
		'\r\n':   [0, 2]
		'\r\r\n': [0, 1, 3]
		'\r\n\n': [0, 2, 3]
		'\n\r':   [0, 1, 2]
	}
	for source, offsets in cases {
		boundaries := (TextModel{source}).boundaries(.utf16)
		lines := []int{len: offsets.len, init: index}
		assert boundaries.map(it.offset) == offsets
		assert boundaries.map(it.position.line) == lines
		assert boundaries.all(it.position.character == 0)
	}
}
