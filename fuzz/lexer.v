module main

import encoding.utf8
import modules.lexer { Kind, Lexed, Token }
import os
import rand

struct Fragment {
	source string
	kinds  []Kind
}

const lexical_fragments = [
	Fragment{
		source: 'module main'
		kinds:  [.kw_module, .whitespace, .identifier]
	},
	Fragment{
		source: '/* a /* b */ c */'
		kinds:  [.block_comment]
	},
	Fragment{
		source: '// line\n'
		kinds:  [.line_comment, .whitespace]
	},
	Fragment{
		source: '0xff + .2e-3'
		kinds:  [.number, .whitespace, .plus, .whitespace, .number]
	},
	Fragment{
		source: "'中\${x}😀'"
		kinds:  [
			.string_start,
			.string_text,
			.interpolation_start,
			.identifier,
			.interpolation_end,
			.string_text,
			.string_end,
		]
	},
	Fragment{
		source: "'\${'\${x}'}'"
		kinds:  [
			.string_start,
			.interpolation_start,
			.string_start,
			.interpolation_start,
			.identifier,
			.interpolation_end,
			.string_end,
			.interpolation_end,
			.string_end,
		]
	},
	Fragment{
		source: '@[heap] struct X {}'
		kinds:  [
			.attribute_start,
			.identifier,
			.right_bracket,
			.whitespace,
			.kw_struct,
			.whitespace,
			.identifier,
			.whitespace,
			.left_brace,
			.right_brace,
		]
	},
	Fragment{
		source: 'a#[..]>>>=1'
		kinds:  [
			.identifier,
			.gated_left_bracket,
			.range,
			.right_bracket,
			.unsigned_shift_assign,
			.number,
		]
	},
	Fragment{
		source: "r'\${x}\\'"
		kinds:  [.raw_string]
	},
	Fragment{
		source: '`😀`'
		kinds:  [.character]
	},
]

fn Campaign.lex_source() ! {
	mut parts := []string{}
	mut expected := []Kind{}
	for _ in 0 .. 1 + rand.intn(12)! {
		fragment := lexical_fragments[rand.intn(lexical_fragments.len)!]
		parts << fragment.source
		parts << '\x00'
		expected << fragment.kinds
		expected << .invalid
	}
	expected << .eof
	source := parts.join('')
	lexed := Campaign.inspect_source(source)
	assert lexed.kinds == expected
	assert lexed.diagnostics.len == parts.len / 2
	bytes := Campaign{}.mutate(source.bytes())!
	Campaign.inspect_source(bytes.bytestr())
	mut arbitrary := []u8{len: rand.intn(256)!}
	for mut byte in arbitrary {
		byte = u8(rand.u32())
	}
	Campaign.inspect_source(arbitrary.bytestr())
}

fn Campaign.inspect_source(source string) &Lexed {
	lexed := Lexed.new(source)
	assert lexed.source == source
	assert lexed.kinds.len > 0
	assert lexed.kinds.len <= source.len + 1
	eof := Token{.eof, source.len, source.len}
	assert lexed.token(lexed.kinds.len - 1) == eof
	valid_utf8 := utf8.validate_str(source)
	mut end := 0
	for index in 0 .. lexed.kinds.len - 1 {
		token := lexed.token(index)
		assert token.kind != .eof
		assert token.start == end
		assert token.end > token.start
		assert token.end <= source.len
		if valid_utf8 && token.end < source.len {
			assert source[token.end] & 0xc0 != 0x80
		}
		end = token.end
	}
	assert end == source.len
	for diagnostic in lexed.diagnostics {
		assert diagnostic.start >= 0
		assert diagnostic.start < diagnostic.end
		assert diagnostic.end <= source.len
	}
	repeated := Lexed.new(source)
	assert repeated.kinds == lexed.kinds
	assert repeated.diagnostics == lexed.diagnostics
	for index in 0 .. lexed.kinds.len {
		assert repeated.token(index) == lexed.token(index)
	}
	Campaign.parse_source(lexed) or { panic(err) }
	return lexed
}

fn Campaign.source_corpus(directory string) ! {
	paths := os.walk_ext(directory, '.v').sorted()
	if paths.len == 0 {
		return error('corpus contains no V files')
	}
	mut bytes := i64(0)
	mut diagnostics := 0
	for path in paths {
		source := os.read_file(path)!
		lexed := Campaign.inspect_source(source)
		bytes += source.len
		diagnostics += lexed.diagnostics.len
	}
	println('${paths.len} source invariant cases passed; bytes=${bytes}')
	println('lexical diagnostics=${diagnostics}')
}
