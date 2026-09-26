module analysis

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Snapshot }

@[heap; noinit]
pub struct File {
pub:
	text   &Snapshot
	syntax &Parse
}

pub fn File.new(snapshot &Snapshot) !&File {
	parsed := Parse.file(Lexed.new(snapshot.content))!
	return &File{snapshot, parsed}
}

pub struct Diagnostic {
pub:
	code    string
	message string
	start   int
	end     int
}

pub fn (f &File) diagnostics() []Diagnostic {
	count := f.syntax.lexical.len + f.syntax.diagnostics.len
	mut diagnostics := []Diagnostic{cap: count}
	for diagnostic in f.syntax.lexical {
		message := match diagnostic.code {
			.unexpected_character { 'unexpected character' }
			.unterminated_comment { 'unterminated block comment' }
			.unterminated_string { 'unterminated string literal' }
			.unterminated_character { 'unterminated character literal' }
			.unterminated_interpolation { 'unterminated string interpolation' }
		}
		code := 'lexer.${diagnostic.code}'
		diagnostics << Diagnostic{code, message, diagnostic.start, diagnostic.end}
	}
	for diagnostic in f.syntax.diagnostics {
		message := match diagnostic.code {
			.expected_declaration { 'expected declaration' }
			.expected_type { 'expected type' }
			.expected_expression { 'expected expression' }
			.expected_token { 'expected ${diagnostic.expected.description()}' }
			.unexpected_token { 'unexpected token' }
			.invalid_format { 'invalid interpolation format' }
		}
		code := 'parser.${diagnostic.code}'
		diagnostics << Diagnostic{code, message, diagnostic.start, diagnostic.end}
	}
	return diagnostics
}
