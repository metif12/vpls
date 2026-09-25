module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.testkit.syntaxmodel { SyntaxModel }
import os

fn Campaign.grammar_corpus(directory string, extensions []string) ! {
	mut paths := []string{}
	for extension in extensions {
		paths << os.walk_ext(directory, extension)
	}
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut clean := 0
	mut bytes := i64(0)
	mut lexical := 0
	mut diagnostics := 0
	for path in paths {
		parsed := Campaign.inspect_grammar_file(path)!
		bytes += parsed.tree.source.len
		lexical += parsed.lexical.len
		diagnostics += parsed.diagnostics.len
		valid := parsed.lexical.len == 0 && parsed.diagnostics.len == 0
		clean += int(valid)
	}
	println('files=${paths.len}; clean=${clean}; bytes=${bytes}')
	println('lexical=${lexical}; syntax=${diagnostics}')
}

fn Campaign.inspect_grammar_file(path string) !&Parse {
	source := os.read_file(path)!
	input := Lexed.new(source)
	model := SyntaxModel{ input: input, entry: .file }
	parsed := model.check()!
	counts := '${parsed.lexical.len}\t${parsed.diagnostics.len}'
	println('file\t${path}\t${source.len}\t${counts}')
	for d in parsed.diagnostics {
		detail := '${d.start}\t${d.end}\t${d.code}\t${d.expected}'
		println('diagnostic\t${path}\t${detail}')
	}
	return parsed
}
