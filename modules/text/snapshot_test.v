module text

fn test_unicode_positions_in_all_encodings() {
	snapshot := Snapshot.new('a中文😀e\u0301\r\nz')!
	bytes := [0, 1, 4, 7, 11, 12, 14]
	utf16 := [0, 1, 2, 3, 5, 6, 7]
	for i, offset in bytes {
		assert snapshot.position(offset, .utf8)! == Position{0, offset}
		assert snapshot.position(offset, .utf16)! == Position{0, utf16[i]}
		assert snapshot.position(offset, .utf32)! == Position{0, i}
		assert snapshot.offset(Position{0, utf16[i]}, .utf16)! == offset
	}
	assert snapshot.position(16, .utf16)! == Position{1, 0}
	assert snapshot.position(17, .utf16)! == Position{1, 1}
}

fn test_empty_lines_and_all_line_endings() {
	for content in ['', '\n', '\r', '\r\n', '\n\r', 'a\rb\nc\r\n'] {
		snapshot := Snapshot.new(content)!
		for line in 0 .. snapshot.index.lines.len {
			position := Position{line, 0}
			offset := snapshot.offset(position, .utf16)!
			assert snapshot.position(offset, .utf16)! == position
		}
	}
	assert Snapshot.new('')!.index.lines.len == 1
	assert Snapshot.new('a\rb\nc\r\n')!.index.lines.len == 4
}

fn test_positions_clamp_beyond_line_end_and_eof() {
	snapshot := Snapshot.new('ab\r\n中')!
	assert snapshot.offset(Position{0, 100}, .utf8)! == 2
	assert snapshot.offset(Position{1, 100}, .utf16)! == 7
	assert snapshot.offset(Position{100, 0}, .utf32)! == 7
}

fn test_invalid_offsets_and_split_scalars_are_rejected() {
	snapshot := Snapshot.new('😀\r\n')!
	for offset in [-1, 1, 2, 3, 5, 7] {
		if _ := snapshot.position(offset, .utf16) {
			assert false, offset.str()
		}
	}
	for position in [Position{-1, 0}, Position{0, -1}, Position{0, 1}] {
		if _ := snapshot.offset(position, .utf16) {
			assert false
		}
	}
	if _ := snapshot.offset(Position{0, 2}, .utf8) {
		assert false
	}
	if _ := Snapshot.new([u8(0xff)].bytestr()) {
		assert false
	}
}

fn test_sequential_edits_preserve_old_snapshots() {
	original := Snapshot.new('abc\r\ndef')!
	first := Edit{Range{Position{0, 1}, Position{0, 2}}, '😀\n中'}
	second := Edit{Range{Position{1, 1}, Position{1, 2}}, 'x'}
	updated := original.apply([first, second], .utf16)!
	assert original.content == 'abc\r\ndef'
	assert updated.content == 'a😀\n中x\r\ndef'
	assert updated.index.lines == Snapshot.new(updated.content)!.index.lines
}

fn test_reindex_handles_crlf_forming_and_splitting_at_edit_edges() {
	for content in ['a\rb\nc', 'a\r\nb\nc', '\n\r\n', 'abc', ''] {
		original := Snapshot.new(content)!
		for row in 0 .. original.index.lines.len {
			for inserted in ['', '\r', '\n', '\r\n', '😀\n\n'] {
				position := Position{row, 0}
				edit := Edit{Range{position, position}, inserted}
				updated := original.edit(edit, .utf16)!
				fresh := Snapshot.new(updated.content)!
				assert updated.index.lines == fresh.index.lines
			}
		}
	}
}

fn test_no_op_and_full_replacement() {
	original := Snapshot.new('abc')!
	assert voidptr(original.apply([], .utf8)!) == voidptr(original)
	assert voidptr(original.edit(Edit{ text: 'abc' }, .utf8)!) == voidptr(original)
	edit := Edit{Range{Position{0, 1}, Position{0, 2}}, 'b'}
	assert voidptr(original.edit(edit, .utf16)!) == voidptr(original)
	assert original.edit(Edit{ text: '😀' }, .utf16)!.content == '😀'
}

fn test_invalid_edit_does_not_modify_source() {
	original := Snapshot.new('abc')!
	range := Range{Position{0, 2}, Position{0, 1}}
	if _ := original.edit(Edit{range, 'x'}, .utf16) {
		assert false
	}
	assert original.content == 'abc'
}
