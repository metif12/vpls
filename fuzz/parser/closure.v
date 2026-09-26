module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const closure_headers = [
	'fn () int { return ',
	'fn [] () int { return ',
	'fn [value] () int { return ',
	'fn [mut total, shared data] (item int) int { return ',
	'fn [value] [T] (item T) int { return ',
	'fn [T] (item T) int { return ',
]

const closure_binding_texts = {
	2: ['value']
	3: ['mut total', 'shared data']
	4: ['value']
	5: ['T']
}

fn Campaign.function_expression() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	depth := 1 + rand.intn(12)!
	mut builder := strings.new_builder(0)
	mut bindings := []string{}
	mut parameters := []string{}
	mut generics := []string{}
	mut lists := 0
	for _ in 0 .. depth {
		choice := rand.intn(closure_headers.len)!
		builder.write_string(closure_headers[choice])
		builder.write_string(ending)
		bindings << closure_binding_texts[choice]
		lists += int(choice > 0)
		if choice >= 3 {
			parameters << 'item'
		}
		if choice == 4 {
			generics << '[T]'
		}
	}
	builder.write_string('value')
	builder.write_string(ending)
	for _ in 0 .. depth {
		builder.write_u8(`}`)
		builder.write_string(ending)
	}
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.expression(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input }
	model.verify(parsed)
	model.deterministic(parsed)!
	text_kinds := [
		Kind.closure_binding,
		.parameter_name,
		.generic_parameters,
	]
	shape := Shape.new(parsed.tree, text_kinds)
	assert shape.texts[.closure_binding] == bindings
	assert shape.texts[.parameter_name] == parameters
	assert shape.texts[.generic_parameters] == generics
	assert shape.kinds.filter(it == .closure_bindings).len == lists
	assert shape.kinds.filter(it == .function_expression).len == depth
	assert shape.kinds.filter(it == .return_statement).len == depth
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
