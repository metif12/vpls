module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { SyntaxModel }
import rand

const source_line_endings = ['\n', '\r\n', '\r']

fn Campaign.source_file() ! {
	ending := rand.element(source_line_endings)!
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
		parts << 'struct Sample_${index}[T] {'
		parts << ' Base[T]'
		parts << 'pub mut:'
		parts << ' value T'
		parts << ' nested struct { bytes []u8 }'
		parts << ' size int = ${rand.intn(256)!}'
		parts << '}'
		parts << 'enum Choice_${index} as u8 {'
		parts << ' first = ${rand.intn(64)!}'
		parts << ' second'
		parts << '}'
		parts << 'union Number_${index} { integer i64; decimal f64 }'
		parts << 'interface Reader_${index}[T] {'
		parts << ' read(buffer []u8) !T'
		parts << '}'
		expected << .struct_declaration
		expected << .enum_declaration
		expected << .union_declaration
		expected << .interface_declaration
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
	parsed := EntryPoint.file.parse(input)!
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
	assert statements[.field_declaration] == count * 6
	assert statements[.enum_variant] == count * 2
	assert statements[.interface_method] == count
	assert statements[.embedded_type] == count
	assert statements[.member_section] == count
	Campaign.parse_mutation(source)!
}
