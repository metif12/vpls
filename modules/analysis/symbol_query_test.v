module analysis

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
		query := SymbolQuery.new(text)
		assert names.filter(query.matches(it)) == matched, text
	}
}

fn test_symbol_query_prefix_fallback_and_long_repeated_names() {
	name := 'a'.repeat(100000) + 'B'
	query := SymbolQuery.new('A'.repeat(10000) + 'b')
	assert query.matches(name)
	assert !query.matches(name[..name.len - 1])
	assert SymbolQuery.new('ababac').matches('ababababac')
	assert !SymbolQuery.new('ababac').matches('ababababab')
	assert SymbolQuery.new('').matches('')
}
