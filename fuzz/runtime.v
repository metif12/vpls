module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const runtime_openings = [
	'lock state; rlock other { ',
	'select { else { ',
	'|mut value| { return ',
	'dump(',
	'spawn run(',
	'channel <- ',
	'if mut a, b := fetch() { ',
	'_likely_(',
	'consume(mut buffer, shared state, ...values, ',
	'fn () { static mut count := 0; goto done; done: return ',
]

const runtime_closings = [
	'}',
	'}}',
	'}',
	')',
	')',
	'',
	'} else { 0 }',
	')',
	')',
	'}()',
]

const runtime_kinds = [
	Kind.lock_expression,
	.select_expression,
	.lambda_expression,
	.builtin_expression,
	.launch_expression,
	.send_expression,
	.guard_bindings,
	.builtin_expression,
	.argument,
	.goto_statement,
]

fn Campaign.runtime_expression() ! {
	depth := 1 + rand.intn(12)!
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	mut builder := strings.new_builder(0)
	mut choices := []int{}
	mut expected := map[Kind]int{}
	for _ in 0 .. depth {
		choice := rand.intn(runtime_openings.len)!
		opening := runtime_openings[choice]
		builder.write_string(opening)
		separator := if opening.ends_with('return ') { '' } else { ending }
		builder.write_string(separator)
		choices << choice
		count := if choice == 8 { 3 } else { 1 }
		expected[runtime_kinds[choice]] += count
	}
	builder.write_string('value')
	builder.write_string(ending)
	for choices.len > 0 {
		builder.write_string(runtime_closings[choices.pop()])
		builder.write_string(ending)
	}
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.expression(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input }
	model.verify(parsed)
	model.deterministic(parsed)!
	shape := Shape.new(parsed.tree, [])
	for kind, count in expected {
		assert shape.kinds.filter(it == kind).len == count, source
	}
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}

const runtime_operators = [
	'+',
	'-',
	'*',
	'/',
	'%',
	'**',
	'==',
	'<',
	'[]',
	'[]=',
]

fn Campaign.extended_declarations() ! {
	count := 1 + rand.intn(8)!
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	mut builder := strings.new_builder(0)
	mut operators := []string{}
	mut clauses := []string{}
	for index in 0 .. count {
		clause := 'implements Reader[T], pkg.Writer'
		builder.write_string('struct Item_${index}[T] ${clause} {')
		builder.write_string(ending)
		builder.write_string('pub module_mut:')
		builder.write_string(ending)
		builder.write_string('volatile value int @[custom]')
		builder.write_string(ending)
		builder.write_string('}')
		builder.write_string(ending)
		operator := runtime_operators[rand.intn(runtime_operators.len)!]
		signature := 'fn (self Item_${index}) ${operator}(other int) int {'
		builder.write_string(signature)
		builder.write_string(' return other }')
		builder.write_string(ending)
		operators << operator
		clauses << clause
	}
	builder.write_string('interface Reader { read[T](value T) !T }')
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.file(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(parsed)
	model.deterministic(parsed)!
	shape := Shape.new(parsed.tree, [.operator_name, .implements_clause])
	assert shape.texts[.operator_name] == operators
	assert shape.texts[.implements_clause] == clauses
	assert shape.kinds.filter(it == .member_section).len == count
	assert shape.kinds.filter(it == .interface_method).len == 1
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
