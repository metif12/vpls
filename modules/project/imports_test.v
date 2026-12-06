module project

fn test_git_directories_consume_nul_records_at_any_chunk_boundary() {
	data := 'a.v\0aa/b.v\0aa/c.v\0bb/中/v.mod\0name\\with.v\0'
	expected := ['.', 'aa', 'bb/中']
	for width in 1 .. data.len + 1 {
		mut found := GitDirectories{}
		for start := 0; start < data.len; start += width {
			end := int_min(start + width, data.len)
			found.collect(data[start..end])
		}
		assert found.pending.len == 0
		assert found.dirs.keys().sorted() == expected
	}
}
