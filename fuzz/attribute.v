module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const attribute_sources = [
	'inline',
	'custom: 1 + 2',
	"deprecated('old', after: '2026')",
	'if linux && custom ?',
	'custom(value: nested(1, 2))',
	'unsafe',
	"'custom'",
]

const attribute_arguments = {
	2: ["'old'", "after: '2026'"]
	4: ['value: nested(1, 2)']
}

fn Campaign.attributed_declarations() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	count := 1 + rand.intn(8)!
	mut builder := strings.new_builder(0)
	mut attributes := []string{}
	mut arg_texts := []string{}
	mut declarations := []string{}
	mut names := []string{}
	for index in 0 .. count {
		start := builder.len
		Campaign.attribute_group(mut builder, mut attributes, mut arg_texts)!
		builder.write_string(ending)
		name := 'work_${index}'
		builder.write_string('pub fn ${name}() {}')
		declarations << builder[start..].bytestr()
		names << name
		builder.write_string(ending)
	}
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.file(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(parsed)
	model.deterministic(parsed)!
	text_kinds := [
		Kind.attribute,
		.attribute_argument,
		.function_declaration,
		.declaration_name,
	]
	shape := Shape.new(parsed.tree, text_kinds)
	assert shape.texts[.attribute] == attributes
	assert shape.texts[.attribute_argument] == arg_texts
	assert shape.texts[.function_declaration] == declarations
	assert shape.texts[.declaration_name] == names
	assert shape.kinds.filter(it == .attribute_list).len == count
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}

fn Campaign.attribute_group(mut builder strings.Builder,
	mut attributes []string, mut arg_texts []string) ! {
	builder.write_string('@[')
	count := 1 + rand.intn(6)!
	for index in 0 .. count {
		separator := if index == 0 { '' } else { '; ' }
		builder.write_string(separator)
		choice := rand.intn(attribute_sources.len)!
		attribute := attribute_sources[choice]
		builder.write_string(attribute)
		attributes << attribute
		arg_texts << attribute_arguments[choice]
	}
	builder.write_u8(`]`)
}
