module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import rand
import tests.support.syntaxmodel { SyntaxModel }

fn Campaign.source_file() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	count := 1 + rand.intn(8)!
	mut parts := [
		'module generated',
		'import math as m',
		'type Value = int | f64',
		'const limit = 2 + 3',
	]
	mut expected := [
		Kind.module_declaration,
		.import_declaration,
		.type_declaration,
		.const_declaration,
	]
	for index in 0 .. count {
		parts << 'fn sample_${index}[T](a, b int, x T) int {'
		parts << 'mut result := a + b'
		parts << 'result += ${rand.intn(10)!}'
		parts << '{ consume(result) }'
		parts << 'return result'
		parts << '}'
		expected << .function_declaration
	}
	source := parts.join(ending)
	input := Lexed.new(source)
	parsed := Parse.file(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(parsed)
	model.deterministic(parsed)!
	mut actual := []Kind{}
	mut items := parsed.tree.root().children()
	for item in items {
		if item.kind != .token {
			actual << item.kind
		}
	}
	assert actual == expected
	mut statements := map[Kind]int{}
	mut walk := parsed.tree.walk()
	for element in walk {
		statements[element.kind]++
	}
	statement_kinds := [
		Kind.local_declaration,
		.assignment_statement,
		.expression_statement,
		.return_statement,
	]
	for kind in statement_kinds {
		assert statements[kind] == count
	}
	bytes := Campaign{}.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
