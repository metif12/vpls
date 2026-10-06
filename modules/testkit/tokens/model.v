module tokens

import modules.text { Snapshot, Encoding, Position }
import modules.testkit.text as textkit { Coordinates, TextModel }

pub struct TokenModel {
pub:
	text     &Snapshot
	encoding Encoding
}

pub fn (m TokenModel) verify(data []u32) map[int]u32 {
	model := TextModel{m.text.content}
	coordinates := Coordinates(model.boundaries(m.encoding))
	mut kinds := map[int]u32{}
	assert data.len % 5 == 0
	mut line, mut column, mut end := 0, 0, 0
	for index := 0; index < data.len; index += 5 {
		line += int(data[index])
		column = if data[index] == 0 { column } else { 0 }
		column += int(data[index + 1])
		length := int(data[index + 2])
		assert length > 0
		position := Position{line, column}
		start := coordinates.offset(position) or { panic(err) }
		finish := Position{line, column + length}
		next := coordinates.offset(finish) or { panic(err) }
		assert start >= end
		assert next > start
		kinds[start] = data[index + 3]
		end = next
	}
	return kinds
}
