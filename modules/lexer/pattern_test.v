module lexer

fn test_folded_pattern_preserves_bytes_and_bounds_prefix_work() {
	content := 'A'.repeat(8192) + '\x00中😀Ää'
	for length in [0, 1, 2, 15, 255, 256, 1024, 9000] {
		needle := 'b' + 'a'.repeat(length)
		pattern := Pattern.folded(needle)
		assert !pattern.contains(content)
		assert pattern.contains(content + needle.to_upper_ascii())
		assert pattern.contains(needle.to_upper_ascii() + content)
	}
	for needle in ['', 'a', '\x00中😀', 'Ä', 'ä', '終', '😀Ää'] {
		pattern := Pattern.folded(needle)
		lowered := content.to_lower_ascii()
		assert pattern.contains(content) == lowered.contains(pattern.text)
	}
}

fn test_folded_search_accepts_patterns_wider_than_u16() {
	needle := 'Needle' + '_'.repeat(int(max_u16) + 1)
	content := 'prefix'.repeat(20000) + needle
	folded := Pattern.folded(needle)
	assert folded.contains(content.to_upper_ascii())
	assert !folded.contains(content[..content.len - 1])
}

fn test_pattern_matches_independent_search() {
	mut state := u64(20261020)
	for sample in 0 .. 2048 {
		mut bytes := []u8{len: sample % 513}
		for slot in 0 .. bytes.len {
			state = state * u64(6364136223846793005) + 1
			bytes[slot] = u8(state >> 32)
		}
		content := bytes.bytestr()
		start := int(state % u64(bytes.len + 1))
		needle := content.substr_unsafe(start, content.len)
		folded := Pattern.folded(needle)
		lowered := content.to_lower_ascii()
		assert folded.contains(content) == lowered.contains(folded.text)
	}
}

fn test_symbol_queries_match_substrings_without_changing_unicode() {
	names := ['Row', 'Arrow', 'ROW', 'row_value', '中Row😀', '', 'Ä', 'ä']
	row_names := names[..5]
	unicode_names := ['中Row😀']
	expected := {
		'':    names
		'row': row_names
		'ROW': row_names
		'ow_': ['row_value']
		'rw':  []string{}
		'中r': unicode_names
		'😀':  unicode_names
		'Ä':   ['Ä']
		'ä':   ['ä']
	}
	for text, matched in expected {
		query := Pattern.folded(text)
		assert names.filter(query.contains(it)) == matched, text
	}
}

fn test_symbol_query_prefix_fallback_and_long_repeated_names() {
	name := 'a'.repeat(100000) + 'B'
	query := Pattern.folded('A'.repeat(10000) + 'b')
	assert query.contains(name)
	assert !query.contains(name[..name.len - 1])
	repeated := Pattern.folded('ababac')
	empty := Pattern.folded('')
	assert repeated.contains('ababababac')
	assert !repeated.contains('ababababab')
	assert empty.contains('')
}
