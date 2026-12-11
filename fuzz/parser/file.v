module main

import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
import rand

const source_line_endings = ['\n', '\r\n', '\r']

fn Campaign.source_file() !&Parse {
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
	parsed := SyntaxModel.valid(source, .file)!
	mut actual := []Kind{}
	mut items := parsed.tree.root().children()
	for {
		item := items.node() or { break }
		actual << item.kind
	}
	assert actual == expected
	mut nodes := {
		Kind.local_declaration: count
		.assignment_statement:  count
		.expression_statement:  count
		.return_statement:      count
		.field_declaration:     count * 6
		.enum_variant:          count * 2
		.interface_method:      count
		.embedded_type:         count
		.member_section:        count
	}
	Shape.verify_counts(parsed.tree, mut nodes)
	return parsed
}
