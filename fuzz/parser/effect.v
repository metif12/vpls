module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const defer_nodes = [Kind.defer_statement]

const function_defer_nodes = [Kind.defer_statement, .defer_mode]

const unsafe_nodes = [Kind.unsafe_expression]

const effect_wrappers = {
	'defer {':     defer_nodes
	'defer(fn) {': function_defer_nodes
	'unsafe {':    unsafe_nodes
}

const effect_prefixes = effect_wrappers.keys()

const effect_assertions = [
	'assert ready',
	"assert ready, 'message'",
	'assert compare(a, b), explain(a, b)',
	'assert if ready { true } else { false }',
	'assert match value { 0 { false } else { true } }',
]

const effect_structure = [
	Kind.defer_statement,
	.defer_mode,
	.unsafe_expression,
	.assert_statement,
]

fn Campaign.effect_statements() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	depth := 1 + rand.intn(12)!
	mut builder := strings.new_builder(0)
	mut expected := []Kind{}
	builder.write_string('fn generated() {')
	builder.write_string(ending)
	for _ in 0 .. depth {
		prefix := effect_prefixes[rand.intn(effect_prefixes.len)!]
		builder.write_string(prefix)
		builder.write_string(ending)
		expected << effect_wrappers[prefix]
	}
	assertion := effect_assertions[rand.intn(effect_assertions.len)!]
	builder.write_string(assertion)
	builder.write_string(ending)
	expected << .assert_statement
	for _ in 0 .. depth + 1 {
		builder.write_u8(`}`)
		builder.write_string(ending)
	}
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.file(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(parsed)
	model.deterministic(parsed)!
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it in effect_structure) == expected, source
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
