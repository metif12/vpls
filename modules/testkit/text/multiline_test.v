module text

import modules.text { Snapshot }

fn test_multiline_ranges_match_independent_scalar_line_numbers() {
	source := 'a😀\r\n中\rb\n'
	snapshot := Snapshot.new(source)!
	model := TextModel{source}
	boundaries := model.boundaries(.utf16)
	for index, start in boundaries {
		ends := boundaries[index..]
		expected := ends.map(it.position.line != start.position.line)
		next := snapshot.next_line(start.offset)!
		actual := ends.map(it.offset >= next)
		assert actual == expected
	}
}

fn test_next_line_follows_complete_crlf_and_skips_the_final_row() {
	snapshot := Snapshot.new('a\r\nb')!
	assert snapshot.next_line(0)! == 3
	assert snapshot.next_line(2)! == 3
	assert snapshot.next_line(3)! == max_int
	assert Snapshot.new('')!.next_line(0)! == max_int
}

fn test_next_line_rejects_outside_and_split_scalar_offsets() {
	snapshot := Snapshot.new('😀')!
	for offset in [-1, 1, 5] {
		snapshot.next_line(offset) or { continue }
		assert false
	}
}
