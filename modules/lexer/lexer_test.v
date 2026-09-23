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
	assert lexed.token(lexed.kinds.len - 1) == Token{.eof, source.len, source.len}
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
	cases := [
		LexicalCase{
			source: 'fn module mut pub return struct enum interface'
			kinds:  [.kw_fn, .kw_module, .kw_mut, .kw_pub, .kw_return, .kw_struct, .kw_enum,
				.kw_interface]
		},
		LexicalCase{
			source: '__global __offsetof _likely_ _unlikely_ atomic volatile'
			kinds:  [.kw_global, .kw_offsetof, .kw_likely, .kw_unlikely, .kw_atomic, .kw_volatile]
		},
		LexicalCase{
			source: '@type @FN _ name123 fnx @'
			kinds:  [.identifier, .identifier, .identifier, .identifier, .identifier, .identifier]
		},
		LexicalCase{
			source: 'true false none nil shared rlock isreftype spawn'
			kinds:  [.kw_true, .kw_false, .kw_none, .kw_nil, .kw_shared, .kw_rlock, .kw_isreftype,
				.kw_spawn]
		},
	]
	for c in cases {
		c.verify()
	}
}

fn test_operators_use_longest_match() {
	cases := [
		LexicalCase{
			source: '>>>= >>> >>= >> >= > <<= << <= < <-'
			kinds:  [.unsigned_shift_assign, .unsigned_shift, .right_shift_assign, .right_shift,
				.greater_equal, .greater, .left_shift_assign, .left_shift, .less_equal, .less,
				.arrow]
		},
		LexicalCase{
			source: '**= ** *= * ... .. . ++ += + -- -= -'
			kinds:  [.power_assign, .power, .star_assign, .star, .ellipsis, .range, .dot, .increment,
				.plus_assign, .plus, .decrement, .minus_assign, .minus]
		},
		LexicalCase{
			source: '&& &= & || |= | ^= ^ /= / %= % == = != ! := :'
			kinds:  [.logical_and, .and_assign, .ampersand, .logical_or, .or_assign, .pipe,
				.xor_assign, .caret, .slash_assign, .slash, .percent_assign, .percent, .equal,
				.assign, .not_equal, .bang, .declare, .colon]
		},
		LexicalCase{
			source: '( ) [ ] { } , ; ? $ ~ @[ #['
			kinds:  [.left_paren, .right_paren, .left_bracket, .right_bracket, .left_brace,
				.right_brace, .comma, .semicolon, .question, .dollar, .bit_not, .attribute_start,
				.gated_left_bracket]
		},
		LexicalCase{
			source: 'a!in b a!is T'
			kinds:  [.identifier, .bang, .kw_in, .identifier, .identifier, .bang, .kw_is, .identifier]
		},
	]
	for c in cases {
		c.verify()
	}
}

fn test_number_boundaries_preserve_ranges_and_members() {
	cases := [
		LexicalCase{
			source: '0 123 1_000 0xff 0XFF 0o17 0O17 0b10 0B10'
			kinds:  [.number, .number, .number, .number, .number, .number, .number, .number, .number]
		},
		LexicalCase{
			source: '1.25 .5 1e9 2E-3 1.e+2 1. 5_0.1_2'
			kinds:  [.number, .number, .number, .number, .number, .number, .number]
		},
		LexicalCase{
			source: '1..2 1...2 1.str() .name'
			kinds:  [.number, .range, .number, .number, .ellipsis, .number, .number, .dot, .identifier,
				.left_paren, .right_paren, .dot, .identifier]
		},
		LexicalCase{
			source: '0x 0b102 1__2 1e+ 12name'
			kinds:  [.number, .number, .number, .number, .number, .identifier]
		},
	]
	for c in cases {
		c.verify()
	}
}

fn test_comments_nest_and_keep_line_endings_separate() {
	source := '/* outer /* inner */ tail */x// end\r\ny'
	lexed := Lexed.new(source)
	assert lexed.diagnostics.len == 0
	assert lexed.kinds == [Kind.block_comment, .identifier, .line_comment, .whitespace, .identifier,
		.eof]
	assert source[lexed.token(0).start..lexed.token(0).end] ==
		'/* outer /* inner */ tail */'
	assert source[lexed.token(3).start..lexed.token(3).end] == '\r\n'
}

fn test_directives_shebang_bom_and_gated_index() {
	source := '\xef\xbb\xbf#!/usr/bin/env -S v run\r\n#include <stdio.h>\nx#[..]'
	lexed := Lexed.new(source)
	assert lexed.diagnostics.len == 0
	assert lexed.kinds == [Kind.bom, .shebang, .whitespace, .directive, .whitespace, .identifier,
		.gated_left_bracket, .range, .right_bracket, .eof]
	assert Lexed.new('x\n#!line').kinds[2] == .directive
}

fn test_plain_raw_javascript_and_character_literals() {
	cases := [
		LexicalCase{
			source: '\'\' "" \'中😀\n文\''
			kinds:  [.string_start, .string_end, .string_start, .string_end, .string_start,
				.string_text, .string_end]
		},
		LexicalCase{
			source: 'r\'raw \\ \${x}\' r"x"'
			kinds:  [.raw_string, .raw_string]
		},
		LexicalCase{
			source: '`中` `\\`` c\'\\n\' c"a"'
			kinds:  [.character, .character, .character, .character]
		},
		LexicalCase{
			source: "js'alert(\${x})'"
			kinds:  [.string_start, .string_text, .interpolation_start, .identifier,
				.interpolation_end, .string_text, .string_end]
		},
		LexicalCase{
			source: "'\\\${x} \\' end'"
			kinds:  [.string_start, .string_text, .string_end]
		},
	]
	for c in cases {
		c.verify()
	}
}

fn test_interpolation_lexes_nested_code_and_restores_strings() {
	source := "'a\${Thing{field: 'b\${x}c'}.field}d'"
	c := LexicalCase{
		source: source
		kinds:  [.string_start, .string_text, .interpolation_start, .identifier, .left_brace,
			.identifier, .colon, .string_start, .string_text, .interpolation_start, .identifier,
			.interpolation_end, .string_text, .string_end, .right_brace, .dot, .identifier,
			.interpolation_end, .string_text, .string_end]
	}
	c.verify()
}

fn test_interpolation_comments_literals_and_formatting() {
	source := "'\${f(/* } */ r'}', `}`, c'}'):08.2f}'"
	c := LexicalCase{
		source: source
		kinds:  [.string_start, .interpolation_start, .identifier, .left_paren, .raw_string, .comma,
			.character, .comma, .character, .right_paren, .colon, .number, .identifier,
			.interpolation_end, .string_end]
	}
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
	expected := [Token{.invalid, 0, 4}, Token{.invalid, 4, 5}, Token{.identifier, 5, 6},
		Token{.invalid, 6, 9}, Token{.eof, 9, 9}]
	for index, token in expected {
		assert lexed.token(index) == token
	}
	assert lexed.diagnostics == [Diagnostic{.unexpected_character, 0, 4},
		Diagnostic{.unexpected_character, 4, 5}, Diagnostic{.unexpected_character, 6, 9}]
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
	for source in ['/* body //*/ tail', '/* body /*/ tail'] {
		lexed := Lexed.new(source)
		assert lexed.diagnostics.len == 0
		assert lexed.kinds == [Kind.block_comment, .whitespace, .identifier, .eof]
		assert lexed.token(0).end == source.len - ' tail'.len
	}
	assert Lexed.new('/*/').diagnostics[0].code == .unterminated_comment
}
