module textmodel

import modules.text { Snapshot }

fn test_multiline_ranges_match_independent_scalar_line_numbers() {
	source := 'a😀\r\n中\rb\n'
	snapshot := Snapshot.new(source)!
	model := TextModel{source}
	boundaries := model.boundaries(.utf16)
	for index, start in boundaries {
		ends := boundaries[index..]
		expected := ends.map(it.position.line != start.position.line)
		actual := ends.map(snapshot.is_multiline(start.offset, it.offset)!)
		assert actual == expected
	}
}

fn test_multiline_counts_only_complete_crlf_transitions() {
	snapshot := Snapshot.new('a\r\nb')!
	assert !snapshot.is_multiline(0, 2)!
	assert snapshot.is_multiline(0, 3)!
	assert snapshot.is_multiline(2, 3)!
	assert !snapshot.is_multiline(3, 4)!
	assert !Snapshot.new('')!.is_multiline(0, 0)!
}

fn test_multiline_rejects_reversed_outside_and_split_scalar_ranges() {
	snapshot := Snapshot.new('😀')!
	for start, end in {
		0:  5
		-1: 1
		4:  0
		1:  2
	} {
		snapshot.is_multiline(start, end) or { continue }
		assert false
	}
}
