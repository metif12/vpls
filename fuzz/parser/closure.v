module main

import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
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

fn Campaign.function_expression() !&Parse {
	ending := rand.element(source_line_endings)!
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
	parsed := SyntaxModel.valid(source, .expression)!
	text_kinds := [
		Kind.closure_binding,
		.parameter_name,
		.generic_parameters,
	]
	shape := Shape.new(parsed.tree, text_kinds)
	assert shape.texts[.closure_binding] == bindings
	assert shape.texts[.parameter_name] == parameters
	assert shape.texts[.generic_parameters] == generics
	assert shape.kinds.count(it == .closure_bindings) == lists
	assert shape.kinds.count(it == .function_expression) == depth
	assert shape.kinds.count(it == .return_statement) == depth
	return parsed
}
