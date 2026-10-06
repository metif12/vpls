module text

fn test_cursor_matches_random_access_and_preserves_state_after_errors() {
	snapshot := Snapshot.new('a中😀\r\nb\rc\n𐀀 end')!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		snapshot.check_cursor(encoding)!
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
