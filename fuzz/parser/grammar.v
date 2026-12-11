module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
import os
import rand
import strings

struct Form {
	open  string
	close string
	kind  Kind
}

const grammar_forms = [
	Form{'Item{value: ', '}', .struct_expression},
	Form{'[', ']', .array_literal},
	Form{'map[string]Item{"key": ', '}', .map_expression},
	Form{'$if debug { ', '} $else { 0 }', .comptime_if},
	Form{'$match T { int { ', '} $else { 0 } }', .match_expression},
	Form{'Box[Item]{value: ', '}', .bracket_application},
	Form{'fn (int) { return ', '}', .function_expression},
	Form{'sql db { select from Item where id == ', '}', .sql_expression},
	Form{'asm amd64 { nop ; =r (', ') }', .asm_constraint},
	Form{'fn [capture, mut total] () int { return ', '}', .function_expression},
]

const nested_expressions = ExpressionGrammar{grammar_forms, false}

struct ExpressionGrammar {
	forms     []Form
	multiline bool
}

fn (grammar ExpressionGrammar) generate() !&Parse {
	depth := 1 + rand.intn(12)!
	mut ending := ''
	if grammar.multiline { ending = rand.element(source_line_endings)! }
	mut source := strings.new_builder(256)
	mut closings := []string{cap: depth}
	mut counts := map[Kind]int{}
	for _ in 0 .. depth {
		form := rand.element(grammar.forms)!
		source.write_string(form.open)
		if !form.open.ends_with('return ') { source.write_string(ending) }
		closings << form.close
		counts[form.kind] += if form.kind == .argument { 3 } else { 1 }
	}
	counts[.struct_expression] += counts[.bracket_application]
	source.write_string('value')
	source.write_string(ending)
	for closings.len > 0 {
		source.write_string(closings.pop())
		source.write_string(ending)
	}
	parsed := SyntaxModel.valid(source.str(), .expression)!
	Shape.verify_counts(parsed.tree, mut counts)
	return parsed
}

fn (paths Corpus) grammar() ! {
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
