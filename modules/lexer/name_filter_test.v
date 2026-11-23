module lexer

import modules.task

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

fn test_cancelled_filter_construction_never_publishes_partial_membership() {
	mut token := &task.Cancellation{}
	token.cancel()
	control := task.Control{ token: token }
	for content in ['', 'fn name() {}'] {
		if _ := SourceFilter.new(content, control) {
			assert false
		} else {
			assert err.msg() == 'request cancelled'
		}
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

fn test_candidate_filter_preserves_case_insensitive_substrings() {
	inputs := ['ArrowValue', '@match', 'fn C. /* gap */ puts()', '', 'x']
	for input in inputs {
		filter := SourceFilter.new(input)!
		queries := input.split('').map(Pattern.folded(it))
		assert queries.all(filter.may_contain(it.fragments))
		upper := NameMatch.substring.fragments(input.to_upper_ascii())
		assert filter.may_contain(upper)
	}
	filter := SourceFilter.new('ArrowValue')!
	patterns := ['row', 'ROWV', 'value', 'ArrowValue']
	queries := patterns.map(Pattern.folded(it))
	assert queries.all(filter.may_contain(it.fragments))
	assert queries.all(it.contains('ArrowValue'))
	assert filter.may_contain(NameMatch.substring.fragments(''))
	assert filter.may_contain(NameMatch.substring.fragments('C.puts'))
	missing := NameMatch.substring.fragments('NeverDeclaredHere')
	assert !filter.may_contain(missing)
}

fn test_source_filter_never_rejects_present_identifiers() {
	mut words := []string{}
	for index in 0 .. 2000 {
		words << 'name_${index}'
	}
	filter := SourceFilter.new(words.join(' + '))!
	for word in words {
		assert filter.may_contain(NameMatch.substring.fragments(word)), word
	}
	assert filter.may_contain(NameMatch.substring.fragments(''))
	assert filter.may_contain(NameMatch.substring.fragments('[]'))
	assert filter.may_contain(NameMatch.substring.fragments('C.puts'))
	keywords := SourceFilter.new('@type @match /* type */')!
	assert keywords.may_contain(NameMatch.substring.fragments('type'))
	assert keywords.may_contain(NameMatch.substring.fragments('match'))
	assert !keywords.may_contain(NameMatch.substring.fragments('AbsentName'))
}

fn test_source_filter_preserves_word_boundaries_and_empty_inputs() {
	inputs := ['', 'alpha', 'alpha ', ' alpha', '@alpha', 'alpha中beta']
	alpha := Pattern.folded('alpha')
	beta := Pattern.folded('beta')
	for input in inputs {
		filter := SourceFilter.new(input)!
		assert filter.may_contain(alpha.fragments) == input.contains('alpha')
		assert filter.may_contain(beta.fragments) == input.contains('beta')
	}
}

fn test_source_filter_ignores_nonidentifier_fragments() {
	punctuation := '(){}[]\n\t +-*'.repeat(1000)
	content := punctuation + 'ArrowValue' + punctuation
	filter := SourceFilter.new(content)!
	queries := ['ArrowValue', 'rowv', 'VALUE'].map(Pattern.folded(it))
	assert queries.all(filter.may_contain(it.fragments))
	assert !filter.may_contain(NameMatch.substring.fragments('AbsentName'))
	assert filter.may_contain(NameMatch.substring.fragments('C.puts'))
}

fn test_candidate_storage_depends_on_distinct_fragments() {
	name := 'RepeatedIdentifier'
	short := SourceFilter.new(name)!
	long := SourceFilter.new(name.repeat(10000))!
	short_width := int_max(1, short.words.len)
	long_width := int_max(1, long.words.len)
	assert long_width <= short_width + 1
	assert long.may_contain(NameMatch.substring.fragments(name))
	punctuation := SourceFilter.new('(){}[]\n'.repeat(10000))!
	assert !punctuation.may_contain(NameMatch.substring.fragments(name))
	assert punctuation.words.len == 0
}

fn test_source_matching_agrees_with_symbol_matching_and_checks_cancellation() {
	content := '/* 中😀 */ fn WRAPPER_version() {}'
	queries := ['', 'wrapper', 'WRAPPER_VERSION', '中😀', 'wrong', 'versionx']
	for name in queries {
		query := Pattern.folded(name)
		assert query.may_match_source(content, task.Control{})! ==
			query.contains(content)
	}
	mut token := &task.Cancellation{}
	token.cancel()
	control := task.Control{ token: token }
	query := Pattern.folded('')
	if _ := query.may_match_source('', control) {
		assert false
	}
}

fn test_source_matching_covers_chunk_boundaries_and_long_queries() {
	prefix := 'x'.repeat(4093)
	content := prefix + 'AbCdEf' + prefix
	query := Pattern.folded('abcdef')
	assert query.may_match_source(content, task.Control{})!
	long := Pattern.folded(prefix + 'ABCDEF')
	assert long.may_match_source(content, task.Control{})!
	absent := Pattern.folded(content + 'missing')
	assert !absent.may_match_source(content, task.Control{})!
}

fn test_source_filters_preserve_substrings_and_identifier_endings() {
	embedded := SourceFilter.new('x23d_tail')!
	assert embedded.may_contain(NameMatch.identifier.fragments('23d'))
	words := ['i', 'io', 'fmt', 'find', 'Find', 'file_name', 'v2_Find']
	for name in words {
		source := SourceFilter.new('123' + name)!
		expected := NameMatch.identifier.fragments(name)
		assert source.may_contain(expected)
		query := NameMatch.identifier.fragments(name.to_upper_ascii())
		assert source.may_contain(query)
		check_substrings(source, name)
	}
	last := SourceFilter.new('x.foo /* gap */ .@type')!
	for name in ['foo', 'type'] {
		assert last.may_contain(NameMatch.identifier.fragments(name))
	}
}

fn check_substrings(source SourceFilter, name string) {
	for start in 0 .. name.len {
		for end in start + 1 .. name.len + 1 {
			part := name[start..end].to_upper_ascii()
			query := NameMatch.substring.fragments(part)
			assert source.may_contain(query)
		}
	}
}

fn test_refinement_preserves_lexer_names_in_damaged_and_interpolated_source() {
	quote := "'unused " + r'${mapped.@type}' + "'"
	prefix := '/*' + 'padding'.repeat(2048) + '*/ '
	cases := [
		'fn @match() {}',
		'const data = ' + quote,
		'r' + quote + ' after_raw',
		'js' + quote + ' after_js',
		'c' + quote + ' after_c',
		'fn damaged(x Missing { 7alue2 0xface 3e+2.field',
		'// lost_word\n#flag ignored_word\nremaining',
	]
	for code in cases {
		input := prefix + code
		filter := SourceFilter.new(input)!
		check_indexed_words(filter, code)
	}
}

fn check_indexed_words(filter &SourceFilter, code string) {
	tokens := Lexed.new(code)
	for i, kind in tokens.kinds {
		if !kind.is_word() { continue }
		token := tokens.token(i)
		name := Identifier.unescape(code[token.start..token.end])
		query := NameMatch.identifier.fragments(name)
		assert filter.may_contain(query), name
	}
}

fn test_dense_file_preserves_missing_pairs() {
	alphabet := 'abcdefghijklmnopqrstuvwxyz0123456789'
	mut bytes := []u8{len: 1024 * 1024}
	mut state := u32(24092026)
	for i in 0 .. bytes.len {
		state = state * 1664525 + 1013904223
		bytes[i] = alphabet[(state >> 8) % u32(alphabet.len)]
	}
	body := bytes.bytestr()
	mut stream := FilterStream{}
	end := stream.consume(body)!
	filter := stream.finish(body[end..])!
	assert filter.may_contain(NameMatch.substring.fragments(body[21..35]))
	missing := NameMatch.substring.fragments('word_offset')
	assert filter.layout == .adjacent_pairs
	assert !filter.may_contain(missing)
	complete := SourceFilter.new(body)!
	assert complete == filter
	extended := stream.finish(' word_offset')!
	assert extended.may_contain(missing)
	assert !filter.may_contain(missing)
}

fn test_fragment_windows_preserve_names_across_scan_blocks() {
	names := ['iO', 'ini', 'InIt', 'file_Name', 'name_tail']
	for start in [4093, 4094, 4095, 4096, 4097] {
		padding := ' '.repeat(start)
		for name in names {
			filter := SourceFilter.new(padding + name)!
			check_substrings(filter, name)
			ending := NameMatch.identifier.fragments(name)
			assert filter.may_contain(ending)
		}
	}
}

fn test_small_files_do_not_allocate_the_full_fragment_table() {
	$if gcboehm ? {
		input := 'module app\n' + 'fn read_value() {}\n'.repeat(32)
		query := NameMatch.identifier.fragments('read_value')
		mut found := 0
		samples := 128
		start := gc_heap_usage().total_bytes
		for _ in 0 .. samples {
			filter := SourceFilter.new(input)!
			found += int(filter.may_contain(query))
		}
		allocated := gc_heap_usage().total_bytes - start
		assert found == samples
		assert allocated < uint(samples) * sizeof([fragment_buckets]u64)
	}
}

fn test_query_storage_covers_both_sides_of_the_bucket_limit() {
	unit := 'Repeated_012'
	long := unit.repeat(8192)
	filter := SourceFilter.new('x' + long + 'y')!
	boundary := fragment_buckets / 2
	for length in [boundary - 1, boundary, boundary + 1, long.len] {
		name := long[..length]
		fragments := NameMatch.substring.fragments(name)
		assert filter.may_contain(fragments)
		assert fragments.keys.cap <= fragment_buckets
		mut expected := [fragment_buckets]u64{}
		WordWindow(0).fill(name, mut expected)
		mut actual := [fragment_buckets]u64{}
		for key in fragments.keys { actual[key.bucket] |= key.mask }
		assert actual == expected
	}
}
