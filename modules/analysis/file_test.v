module analysis

import modules.text { Edit, Snapshot }

fn test_clean_file_has_no_diagnostics() {
	source := 'module main\nfn main() { println("中😀") }'
	snapshot := Snapshot.new(source)!
	file := File.new(snapshot)!
	assert file.text == snapshot
	assert file.syntax.tree.root().text() == source
	assert file.diagnostics().len == 0
}

fn test_missing_delimiter_is_a_zero_width_diagnostic_at_eof() {
	source := 'fn main() {'
	file := File.new(Snapshot.new(source)!)!
	expected := Diagnostic{
		code:    'parser.expected_token'
		message: "expected '}'"
		start:   source.len
		end:     source.len
	}
	assert file.diagnostics() == [expected]
}

fn test_old_analysis_survives_text_replacement() {
	snapshot := Snapshot.new('fn main() {')!
	before := File.new(snapshot)!
	issues := before.diagnostics()
	edits := [Edit{ text: 'fn main() {}' }]
	updated := snapshot.apply(edits, .utf16)!
	after := File.new(updated)!
	assert after.diagnostics().len == 0
	assert before.diagnostics() == issues
	assert before.syntax.tree.root().text() == 'fn main() {'
}

fn test_lexical_diagnostics_keep_codes_messages_and_byte_ranges() {
	sources := {
		'§':     'unexpected_character'
		'/*':    'unterminated_comment'
		"'x":    'unterminated_string'
		'`x':    'unterminated_character'
		"'\${x": 'unterminated_interpolation'
	}
	messages := {
		'unexpected_character':       'unexpected character'
		'unterminated_comment':       'unterminated block comment'
		'unterminated_string':        'unterminated string literal'
		'unterminated_character':     'unterminated character literal'
		'unterminated_interpolation': 'unterminated string interpolation'
	}
	for source, expected in sources {
		file := File.new(Snapshot.new(source)!)!
		diagnostics := file.diagnostics()
		matches := diagnostics.filter(it.code == 'lexer.${expected}')
		assert matches.len == 1, source
		assert matches[0].message == messages[expected]
		assert matches[0].start >= 0
		assert matches[0].end == source.len
	}
}

