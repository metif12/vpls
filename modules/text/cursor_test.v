module text

fn test_cursor_matches_random_access_and_preserves_state_after_errors() {
	snapshot := Snapshot.new('a中😀\r\nb\rc\n𐀀 end')!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		snapshot.check_cursor(encoding)!
	}
}

fn test_position_scan_checks_word_boundaries_and_short_tails() {
	for padding in 0 .. 33 {
		prefix := 'x'.repeat(padding)
		content := prefix + 'a中😀\r\n\t\x00"\\b\rc\n𐀀 end' + prefix
		snapshot := Snapshot.new(content)!
		snapshot.check_cursor(.utf8)!
		snapshot.check_cursor(.utf16)!
		snapshot.check_cursor(.utf32)!
	}
}

fn test_line_runs_preserve_ascii_prefixes_and_trailing_lines() {
	for padding in 0 .. 33 {
		prefix := 'x'.repeat(padding)
		first := prefix + '中ascii\r\n'
		second := prefix + '\x00plain\r'
		third := prefix + '😀tail\n'
		content := first + second + third + prefix
		snapshot := Snapshot.new(content)!
		third_start := first.len + second.len
		last_start := third_start + third.len
		assert snapshot.suffix[0] == 0
		assert snapshot.suffix[1] == first.len
		assert snapshot.suffix[2] == third_start
		assert snapshot.suffix[3] == last_start
	}
}

fn (s &Snapshot) check_cursor(encoding Encoding) ! {
	mut cursor := s.cursor(encoding)
	invalid := Position{-1, -1}
	for offset in 0 .. s.content.len + 1 {
		expected := s.position(offset, encoding) or { invalid }
		actual := cursor.advance(offset) or { invalid }
		assert actual == expected
	}
	end := s.position(s.content.len, encoding)!
	assert cursor.advance(s.content.len)! == end
	assert cursor.advance(0) or { invalid } == invalid
	assert cursor.advance(s.content.len + 1) or { invalid } == invalid
}

fn test_cursor_failure_preserves_ascii_and_line_state() {
	source := Snapshot.new('a\n中😀\r\nz')!
	mut cursor := source.cursor(.utf16)
	if _ := cursor.range(2, 4) {
		assert false
	}
	assert cursor.range(0, 2)! == source.range(0, 2, .utf16)!
	assert cursor.advance(5)! == Position{1, 1}
	if _ := cursor.range_at(0, 4) {
		assert false
	}
	assert cursor.offset == 5
	if _, _ := cursor.segment(5, 8) {
		assert false
	}
	assert cursor.offset == 5
	if _ := cursor.advance(10) {
		assert false
	}
	assert cursor.advance(9)! == Position{1, 3}
	assert cursor.advance(11)! == Position{2, 0}
}

fn test_cursor_projects_overlapping_ranges_across_unicode_lines() {
	snapshot := Snapshot.new('a😀b\r\n中xy')!
	mut cursor := snapshot.cursor(.utf16)
	for span in [[1, 11]!, [1, 5]!, [8, 12]!] {
		start, end := span[0], span[1]
		expected := snapshot.range(start, end, .utf16)!
		assert cursor.range_at(start, end)! == expected
		assert cursor.offset == end
	}
}

fn test_indexed_cursor_skips_distant_lines_after_fragment_edits() {
	line := 'a中😀\r\n'
	initial := Snapshot.new(line.repeat(10000))!
	mut buffer := EditBuffer(initial)
	range := Range{Position{5000, 0}, Position{5000, 0}}
	buffer = buffer.apply([Edit{range, 'prefix\n'}], .utf16)!
	snapshot := buffer.snapshot()
	rows := [0, 100, 4999, 5000, 5001, 8000, 10000]
	mut cursor := snapshot.cursor(.utf16)
	for row in rows {
		position := Position{row, 1}
		offset := snapshot.offset(position, .utf16)!
		assert cursor.advance(offset)! == position
	}
	assert initial.offset(Position{9000, 0}, .utf8)! == 9000 * line.len
}
