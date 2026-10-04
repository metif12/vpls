module main

import modules.testkit.text as textkit { TextModel }
import modules.text { Edit, Encoding, Range, Snapshot }
import rand

const text_edit_steps = 8

fn Campaign.text_edits() ! {
	mut model := TextModel{Campaign.string(64)!}
	mut snapshot := Snapshot.new(model.content)!
	for _ in 0 .. text_edit_steps {
		encoding := [Encoding.utf8, .utf16, .utf32][rand.intn(3)!]
		boundaries := model.boundaries(encoding)
		first := rand.intn(boundaries.len)!
		last := first + rand.intn(boundaries.len - first)!
		start := boundaries[first]
		end := boundaries[last]
		inserted := Campaign.string(16)!
		edit := Edit{Range{start.position, end.position}, inserted}
		previous := snapshot
		original := model.content
		snapshot = snapshot.edit(edit, encoding)!
		content := original[..start.offset] + inserted + original[end.offset..]
		model = TextModel{content}
		model.verify(snapshot)!
		assert previous.content == original
	}
}

fn Campaign.string(limit int) !string {
	mut chars := []rune{cap: limit}
	alphabet := 'ab\r\n中文😀é\u0301\u2028'.runes()
	for _ in 0 .. rand.intn(limit + 1)! {
		chars << alphabet[rand.intn(alphabet.len)!]
	}
	return chars.string()
}
