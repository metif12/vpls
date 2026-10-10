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

pub struct Diagnostic {
pub:
	code    string
	message string
	start   int
	end     int
}

pub fn File.new(snapshot &Snapshot) !&File {
	parsed := Parse.file(Lexed.new(snapshot.content))!
	return &File{snapshot, parsed}
}

pub fn (f &File) revise(snapshot &Snapshot) !&File {
	parsed := f.syntax.revise(snapshot.content)!
	return &File{snapshot, parsed}
}

pub fn (f &File) diagnostics() []Diagnostic {
	count := f.syntax.lexical.len + f.syntax.diagnostics.len
	mut diagnostics := []Diagnostic{cap: count}
	for diagnostic in f.syntax.lexical {
		diagnostics << Diagnostic.lexical(diagnostic)
	}
	for diagnostic in f.syntax.diagnostics {
		diagnostics << Diagnostic.syntactic(diagnostic)
	}
	return diagnostics
}

fn Diagnostic.lexical(issue lexer.Diagnostic) Diagnostic {
	message := match issue.code {
		.unexpected_character { 'unexpected character' }
		.unterminated_comment { 'unterminated block comment' }
		.unterminated_string { 'unterminated string literal' }
		.unterminated_character { 'unterminated character literal' }
		.unterminated_interpolation { 'unterminated string interpolation' }
	}
	return Diagnostic{'lexer.${issue.code}', message, issue.start, issue.end}
}

fn Diagnostic.syntactic(issue parser.Diagnostic) Diagnostic {
	message := match issue.code {
		.expected_declaration { 'expected declaration' }
		.expected_type { 'expected type' }
		.expected_expression { 'expected expression' }
		.expected_token { 'expected ${issue.expected.description()}' }
		.unexpected_token { 'unexpected token' }
		.invalid_format { 'invalid interpolation format' }
	}
	return Diagnostic{'parser.${issue.code}', message, issue.start, issue.end}
}
