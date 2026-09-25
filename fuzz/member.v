module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const attributed_member_owners = ['struct', 'union', 'enum', 'interface']

const attributed_member_tails = [' int = 1', ' int', ' = 1', '() !int']

const attributed_member_kinds = [
	Kind.field_declaration,
	.field_declaration,
	.enum_variant,
	.interface_method,
]

fn Campaign.member_attributes() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	owner := rand.intn(attributed_member_owners.len)!
	count := 1 + rand.intn(12)!
	mut builder := strings.new_builder(0)
	mut members := []string{}
	mut attributes := []string{}
	builder.write_string(attributed_member_owners[owner] + ' Item {')
	builder.write_string(ending)
	for index in 0 .. count {
		choice := rand.intn(attribute_sources.len)!
		attribute := attribute_sources[choice]
		member := 'item_${index}' + attributed_member_tails[owner]
		text := member + ' @[' + attribute + ']'
		builder.write_string(text)
		builder.write_string(ending)
		members << text
		attributes << attribute
	}
	builder.write_string('}')
	builder.write_string(ending)
	builder.write_string('@[inline]')
	builder.write_string(ending)
	builder.write_string('fn next() {}')
	attributes << 'inline'
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.file(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(parsed)
	model.deterministic(parsed)!
	kind := attributed_member_kinds[owner]
	shape := Shape.new(parsed.tree, [kind, .attribute, .function_declaration])
	assert shape.texts[kind] == members
	assert shape.texts[.attribute] == attributes
	function := '@[inline]' + ending + 'fn next() {}'
	assert shape.texts[.function_declaration] == [function]
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
