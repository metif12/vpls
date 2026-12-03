module main

import modules.testkit.text as textkit { TextModel }
import modules.lexer { Pattern }
import modules.text { Edit, EditBuffer, Encoding, Range, Snapshot }
import rand

struct PositionEncoding {
	wire  string
	units Encoding
}

const position_encodings = [
	PositionEncoding{'utf-8', .utf8},
	PositionEncoding{'utf-16', .utf16},
	PositionEncoding{'utf-32', .utf32},
]

const document_line_endings = ['\n', '\r', '\r\n']
const text_edit_steps = 8

fn Campaign.text_edits() ! {
	mut model := TextModel{Campaign.string(64)!}
	mut snapshot := Snapshot.new(model.content)!
	mut buffer := EditBuffer(snapshot)
	for step in 0 .. text_edit_steps {
		encoding := rand.element(position_encodings)!.units
		boundaries := model.boundaries(encoding)
		indexed := Snapshot.new(model.content)!
		mut cursor := indexed.cursor(encoding)
		for point in boundaries {
			assert cursor.advance(point.offset)! == point.position
		}
		first := rand.intn(boundaries.len)!
		last := first + rand.intn(boundaries.len - first)!
		start := boundaries[first]
		end := boundaries[last]
		inserted := Campaign.string(16)!
		previous := snapshot
		published := snapshot.content
		original := model.content
		folded := Pattern.folded(inserted)
		lowered := original.to_lower_ascii()
		needle := inserted.to_lower_ascii()
		assert folded.contains(original) == lowered.contains(needle)
		content := original[..start.offset] + inserted + original[end.offset..]
		range := Range{start.position, end.position}
		edit := if rand.intn(2)! == 0 {
			Edit{ text: content }
		} else {
			Edit{range, inserted}
		}
		buffer = buffer.apply([edit], encoding)!
		model = TextModel{content}
		assert previous.content == published
		if step % 3 == 0 {
			snapshot = buffer.snapshot()
			model.verify(snapshot)!
		}
	}
	model.verify(buffer.snapshot())!
}

fn Campaign.string(limit int) !string {
	mut chars := []rune{cap: limit}
	alphabet := 'ab\r\n中文😀é\u0301\u2028'.runes()
	for _ in 0 .. rand.intn(limit + 1)! {
		chars << alphabet[rand.intn(alphabet.len)!]
	}
	return chars.string()
}
