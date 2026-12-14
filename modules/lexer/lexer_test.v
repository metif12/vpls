module lexer

fn test_empty_source_has_only_eof() {
	lexed := Lexed.new('')
	assert lexed.kinds == [Kind.eof]
	assert lexed.token(0) == Token{.eof, 0, 0}
	assert lexed.diagnostics.len == 0
}

fn test_tokens_preserve_all_bytes() {
	source := "module main\r\n\t// 中文\rfn main() { println('😀') }\n"
	lexed := Lexed.new(source)
	assert lexed.diagnostics.len == 0
	mut offset := 0
	mut joined := ''
	for index in 0 .. lexed.kinds.len {
		token := lexed.token(index)
		assert token.start == offset
		assert token.end >= token.start
		joined += source[token.start..token.end]
		offset = token.end
	}
	assert joined == source
	assert lexed.kinds[0] == .kw_module
	eof := Token{.eof, source.len, source.len}
	assert lexed.token(lexed.kinds.len - 1) == eof
}

struct LexicalCase {
	source string
	kinds  []Kind
}

fn (c LexicalCase) verify() {
	lexed := Lexed.new(c.source)
	assert lexed.diagnostics.len == 0, c.source
	actual := lexed.kinds.filter(!it.is_trivia() && it != .eof)
	assert actual == c.kinds, c.source
}

fn test_keywords_and_escaped_identifiers() {
	keywords := {
		'fn':         Kind.kw_fn
		'module':     .kw_module
		'mut':        .kw_mut
		'pub':        .kw_pub
		'return':     .kw_return
		'struct':     .kw_struct
		'enum':       .kw_enum
		'interface':  .kw_interface
		'__global':   .kw_global
		'__offsetof': .kw_offsetof
		'_likely_':   .kw_likely
		'_unlikely_': .kw_unlikely
		'atomic':     .kw_atomic
		'volatile':   .kw_volatile
		'@type':      .identifier
		'@FN':        .identifier
		'_':          .identifier
		'name123':    .identifier
		'fnx':        .identifier
		'@':          .identifier
		'true':       .kw_true
		'false':      .kw_false
		'none':       .kw_none
		'nil':        .kw_nil
		'shared':     .kw_shared
		'rlock':      .kw_rlock
		'isreftype':  .kw_isreftype
		'spawn':      .kw_spawn
	}
	sources := [
		'fn module mut pub return struct enum interface',
		'__global __offsetof _likely_ _unlikely_ atomic volatile',
		'@type @FN _ name123 fnx @',
		'true false none nil shared rlock isreftype spawn',
	]
	for source in sources {
		kinds := source.split(' ').map(keywords[it])
		c := LexicalCase{source, kinds}
		c.verify()
	}
}

fn test_operators_use_longest_match() {
	operators := {
		'>>>=': Kind.unsigned_shift_assign
		'>>>':  .unsigned_shift
		'>>=':  .right_shift_assign
		'>>':   .right_shift
		'>=':   .greater_equal
		'>':    .greater
		'<<=':  .left_shift_assign
		'<<':   .left_shift
		'<=':   .less_equal
		'<':    .less
		'<-':   .arrow
		'**=':  .power_assign
		'**':   .power
		'*=':   .star_assign
		'*':    .star
		'...':  .ellipsis
		'..':   .range
		'.':    .dot
		'++':   .increment
		'+=':   .plus_assign
		'+':    .plus
		'--':   .decrement
		'-=':   .minus_assign
		'-':    .minus
		'&&=':  .logical_and_assign
		'&&':   .logical_and
		'&=':   .and_assign
		'&':    .ampersand
		'||=':  .logical_or_assign
		'||':   .logical_or
		'|=':   .or_assign
		'|':    .pipe
		'^=':   .xor_assign
		'^':    .caret
		'/=':   .slash_assign
		'/':    .slash
		'%=':   .percent_assign
		'%':    .percent
		'==':   .equal
		'=':    .assign
		'!=':   .not_equal
		'!':    .bang
		':=':   .declare
		':':    .colon
		'(':    .left_paren
		')':    .right_paren
		'[':    .left_bracket
		']':    .right_bracket
		'{':    .left_brace
		'}':    .right_brace
		',':    .comma
		';':    .semicolon
		'?':    .question
		'$':    .dollar
		'~':    .bit_not
		'@[':   .attribute_start
		'#[':   .gated_left_bracket
	}
	sources := [
		'>>>= >>> >>= >> >= > <<= << <= < <-',
		'**= ** *= * ... .. . ++ += + -- -= -',
		'&& &= & || |= | ^= ^ /= / %= % == = != ! := :',
		'( ) [ ] { } , ; ? $ ~ @[ #[',
	]
	for source in sources {
		kinds := source.split(' ').map(operators[it])
		c := LexicalCase{source, kinds}
		c.verify()
	}
}

fn test_negated_keywords_keep_separate_tokens() {
	expected := [
		Kind.identifier,
		.bang,
		.kw_in,
		.identifier,
		.identifier,
		.bang,
		.kw_is,
		.identifier,
	]
	c := LexicalCase{'a!in b a!is T', expected}
	c.verify()
}

fn test_number_boundaries_preserve_ranges_and_members() {
	integers := []Kind{len: 9, init: .number}
	floats := []Kind{len: 7, init: .number}
	boundaries := [
		Kind.number,
		.range,
		.number,
		.number,
		.ellipsis,
		.number,
		.number,
		.dot,
		.identifier,
		.left_paren,
		.right_paren,
		.dot,
		.identifier,
	]
	incomplete := [
		Kind.number,
		.number,
		.number,
		.number,
		.number,
		.identifier,
	]
	cases := {
		'0 123 1_000 0xff 0XFF 0o17 0O17 0b10 0B10': integers
		'1.25 .5 1e9 2E-3 1.e+2 1. 5_0.1_2':         floats
		'1..2 1...2 1.str() .name':                  boundaries
		'0x 0b102 1__2 1e+ 12name':                  incomplete
	}
	for source, expected in cases {
		c := LexicalCase{source, expected}
		c.verify()
	}
}

fn test_comments_nest_and_keep_line_endings_separate() {
	source := '/* outer /* inner */ tail */x// end\r\ny'
	lexed := Lexed.new(source)
	assert lexed.diagnostics.len == 0
	expected := [
		Kind.block_comment,
		.identifier,
		.line_comment,
		.whitespace,
		.identifier,
		.eof,
	]
	assert lexed.kinds == expected
	assert source[lexed.token(0).start..lexed.token(0).end] ==
		'/* outer /* inner */ tail */'
	assert source[lexed.token(3).start..lexed.token(3).end] == '\r\n'
}

fn test_directives_shebang_bom_and_gated_index() {
	source := '\xef\xbb\xbf#!/usr/bin/env -S v run\r\n' +
		'#include <stdio.h>\nx#[..]'
	lexed := Lexed.new(source)
	assert lexed.diagnostics.len == 0
	expected := [
		Kind.bom,
		.shebang,
		.whitespace,
		.directive,
		.whitespace,
		.identifier,
		.gated_left_bracket,
		.range,
		.right_bracket,
		.eof,
	]
	assert lexed.kinds == expected
	assert Lexed.new('x\n#!line').kinds[2] == .directive
}

fn test_plain_raw_javascript_and_character_literals() {
	quoted := [
		Kind.string_start,
		.string_end,
		.string_start,
		.string_end,
		.string_start,
		.string_text,
		.string_end,
	]
	raw := [Kind.raw_string, .raw_string]
	characters := []Kind{len: 4, init: .character}
	javascript := [
		Kind.string_start,
		.string_text,
		.interpolation_start,
		.identifier,
		.interpolation_end,
		.string_text,
		.string_end,
	]
	escaped := [
		Kind.string_start,
		.string_text,
		.string_end,
	]
	cases := {
		'\'\' "" \'中😀\n文\'':     quoted
		'r\'raw \\ \${x}\' r"x"':   raw
		'`中` `\\`` c\'\\n\' c"a"': characters
		"js'alert(\${x})'":         javascript
		"'\\\${x} \\' end'":        escaped
	}
	for source, expected in cases {
		c := LexicalCase{source, expected}
		c.verify()
	}
}

fn test_interpolation_lexes_nested_code_and_restores_strings() {
	source := "'a\${Thing{field: 'b\${x}c'}.field}d'"
	expected := [
		Kind.string_start,
		.string_text,
		.interpolation_start,
		.identifier,
		.left_brace,
		.identifier,
		.colon,
		.string_start,
		.string_text,
		.interpolation_start,
		.identifier,
		.interpolation_end,
		.string_text,
		.string_end,
		.right_brace,
		.dot,
		.identifier,
		.interpolation_end,
		.string_text,
		.string_end,
	]
	c := LexicalCase{source, expected}
	c.verify()
}

fn test_interpolation_comments_literals_and_formatting() {
	source := "'\${f(/* } */ r'}', `}`, c'}'):08.2f}'"
	expected := [
		Kind.string_start,
		.interpolation_start,
		.identifier,
		.left_paren,
		.raw_string,
		.comma,
		.character,
		.comma,
		.character,
		.right_paren,
		.colon,
		.number,
		.identifier,
		.interpolation_end,
		.string_end,
	]
	c := LexicalCase{source, expected}
	c.verify()
}

fn test_unterminated_modes_have_opening_ranges() {
	source := "'x\${f('y\${z"
	lexed := Lexed.new(source)
	assert lexed.diagnostics == [
		Diagnostic{.unterminated_string, 0, source.len},
		Diagnostic{.unterminated_interpolation, 2, source.len},
		Diagnostic{.unterminated_string, 6, source.len},
		Diagnostic{.unterminated_interpolation, 8, source.len},
	]
	assert lexed.token(lexed.kinds.len - 1).start == source.len
}

fn test_unterminated_atomic_tokens_keep_their_kind() {
	for source, kind in {
		'/* nested /* x */': Kind.block_comment
		"r'raw":             .raw_string
		'`x':                .character
		"c'x":               .character
	} {
		lexed := Lexed.new(source)
		assert lexed.kinds == [kind, .eof]
		assert lexed.token(0) == Token{kind, 0, source.len}
		assert lexed.diagnostics.len == 1
		assert lexed.diagnostics[0].start == 0
		assert lexed.diagnostics[0].end == source.len
	}
}

fn test_unexpected_unicode_and_nul_are_retained() {
	source := '😀\x00x中'
	lexed := Lexed.new(source)
	expected := [
		Token{.invalid, 0, 4},
		Token{.invalid, 4, 5},
		Token{.identifier, 5, 6},
		Token{.invalid, 6, 9},
		Token{.eof, 9, 9},
	]
	for index, token in expected {
		assert lexed.token(index) == token
	}
	diagnostics := [
		Diagnostic{.unexpected_character, 0, 4},
		Diagnostic{.unexpected_character, 4, 5},
		Diagnostic{.unexpected_character, 6, 9},
	]
	assert lexed.diagnostics == diagnostics
}

fn test_deep_nesting_uses_explicit_storage() {
	depth := 10000
	source := "'\${".repeat(depth) + 'x' + "}'".repeat(depth)
	lexed := Lexed.new(source)
	assert lexed.diagnostics.len == 0
	assert lexed.kinds.len == depth * 4 + 2
	comments := '/*'.repeat(depth) + '*/'.repeat(depth)
	assert Lexed.new(comments).diagnostics.len == 0
}

fn test_operator_prefixes_at_end_of_input() {
	for source, kind in {
		'>':    Kind.greater
		'>>':   .right_shift
		'>>>':  .unsigned_shift
		'>>>=': .unsigned_shift_assign
		'.':    .dot
		'..':   .range
		'...':  .ellipsis
		'*':    .star
		'**':   .power
		'**=':  .power_assign
		'@[':   .attribute_start
		'#[':   .gated_left_bracket
	} {
		lexed := Lexed.new(source)
		assert lexed.kinds == [kind, .eof]
		assert lexed.token(0) == Token{kind, 0, source.len}
		assert lexed.diagnostics.len == 0
	}
}

fn test_trailing_escapes_and_deferred_literal_validation() {
	for source, code in {
		"'\\":  Code.unterminated_string
		'"\\':  .unterminated_string
		'`\\':  .unterminated_character
		"c'\\": .unterminated_character
		"r'\\": .unterminated_string
	} {
		lexed := Lexed.new(source)
		assert lexed.diagnostics == [Diagnostic{code, 0, source.len}]
	}
	source := "'\\q' `ab` 0b102 1e+ '\${x:08.2e}'"
	assert Lexed.new(source).diagnostics.len == 0
}

fn test_overlapping_block_comment_terminators() {
	expected := [Kind.block_comment, .whitespace, .identifier, .eof]
	for source in ['/* body //*/ tail', '/* body /*/ tail'] {
		lexed := Lexed.new(source)
		assert lexed.diagnostics.len == 0
		assert lexed.kinds == expected
		assert lexed.token(0).end == source.len - ' tail'.len
	}
	assert Lexed.new('/*/').diagnostics[0].code == .unterminated_comment
}

fn test_keyword_classification_excludes_identifiers_and_symbols() {
	for kind in [Kind.kw_as, .kw_fn, .kw_global, .kw_volatile] {
		assert kind.is_keyword()
	}
	others := [
		Kind.identifier,
		.eof,
		.gated_left_bracket,
		.number,
		.string_end,
	]
	for kind in others {
		assert !kind.is_keyword()
	}
}

fn test_token_random_access_after_growth() {
	source := 'a + '.repeat(1000)
	lexed := Lexed.new(source)
	assert (lexed.offsets as []u32).len == lexed.kinds.len + 1
	assert lexed.kinds.len == 4001
	assert lexed.token(4000) == Token{.eof, source.len, source.len}
	for index := 999; index >= 0; index-- {
		offset := index * 4
		assert lexed.token(offset) == Token{.identifier, offset, offset + 1}
		assert lexed.token(offset + 2) == Token{.plus, offset + 2, offset + 3}
	}
}

fn test_token_offset_representations_agree() {
	sources := ['', 'a', 'a '.repeat(512), '/* 中😀 */ fn name() {}\r\n']
	for source in sources {
		mut compact_buffer := TokenBuffer{}
		mut wide_buffer := TokenBuffer{}
		compact := compact_buffer.lex[u32](source)
		wide := wide_buffer.lex[int](source)
		assert compact.kinds == wide.kinds
		assert compact.diagnostics == wide.diagnostics
		assert compact.offsets is []u32
		assert wide.offsets is []int
		assert compact.kinds.flags.has(.noscan_data)
		assert (compact.offsets as []u32).flags.has(.noscan_data)
		assert (wide.offsets as []int).flags.has(.noscan_data)
		for index in 0 .. compact.kinds.len {
			assert compact.token(index) == wide.token(index)
		}
	}
}

fn test_identifier_prefilter_rejects_longer_names_and_keeps_recovery_tokens() {
	present := [
		'find',
		'x.find()',
		'@find',
		'find.find',
		'/* find */',
		'"find"',
	]
	absent := ['', 'find_index', 'find2', 'find_finder']
	for source in present {
		assert Identifier.find(source, 'find', 0) != none
	}
	for source in absent {
		assert Identifier.find(source, 'find', 0) == none
	}
	assert Identifier.find('find_index find', 'find', 0)? == 11
	assert Identifier.find('中文 find 中文', 'find', 1)? == 7
	name := 'read_event'
	source := '_event bad_event 7read_event'
	assert Identifier.find(source, name, 6)? == 18
	assert Identifier.find(source, name, 19) == none
	assert Identifier.find('_event wrong_event read_events', name, 0) == none
	compound := 'write_long_event'
	values := '_event read_long_event write_long_event'
	assert Identifier.find(values, compound, 0)? == 23
	assert Identifier.find('_event write_long_events', compound, 0) == none
	assert Identifier.find('event_ else', 'event_', 0)? == 0
	assert Identifier.find('a + b', '+', 1)? == 2
	assert Identifier.find('anything', '', 8)? == 8
}

fn test_identifier_prefilter_never_excludes_scanned_identifiers() {
	inputs := ['7alue2', '1_foo', '1efoo', '1e2foo', '@find', 'name_0']
	source := inputs.join(' ')
	input := Lexed.new(source)
	for slot, kind in input.kinds {
		if kind != .identifier { continue }
		token := input.token(slot)
		text := source[token.start..token.end]
		name := Identifier.unescape(text)
		start := token.end - name.len
		assert Identifier.find(source, name, token.start)? == start
	}
	word := 'middle_name'
	for width in 0 .. 24 {
		prefix := '中mxme middle_names ' + 'x'.repeat(width)
		content := prefix + word + ' middle_noise '
		assert Identifier.find(content, word, 1)? == prefix.len
		assert Identifier.find(content, word, prefix.len + 1) == none
	}
}

fn test_quote_windows_preserve_escapes_and_split_interpolation() {
	for width in [4094, 4095, 4096, 4097, 8191] {
		text := 'x'.repeat(width)
		escaped := '"' + text + '\\"' + text + '"'
		quoted := [Kind.string_start, .string_text, .string_end]
		LexicalCase{escaped, quoted}.verify()
		interpolated := '"' + text + r'${value}' + text + '"'
		parts := [
			Kind.string_start,
			.string_text,
			.interpolation_start,
			.identifier,
			.interpolation_end,
			.string_text,
			.string_end,
		]
		LexicalCase{interpolated, parts}.verify()
		raw := "r'" + text + '\x00' + text + "'"
		LexicalCase{raw, [Kind.raw_string]}.verify()
		unfinished := '"' + text + '\\'
		scanned := Lexed.new(unfinished)
		expected := Diagnostic{.unterminated_string, 0, unfinished.len}
		assert scanned.diagnostics == [expected]
	}
}
