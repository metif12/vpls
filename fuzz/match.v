module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const match_single = [Kind.match_pattern]

const match_alternatives = [Kind.match_pattern, .match_pattern]

const match_range = [Kind.match_pattern, .range_expression]

const match_forms = {
	'0':                    match_single
	'.red, .blue':          match_alternatives
	'int, string':          match_alternatives
	'Flag.on':              match_single
	"'first', 'second'":    match_alternatives
	'-2 ... 2':             match_range
	'low + 1 ... high - 1': match_range
}

const match_sources = match_forms.keys()

const match_structure = [
	Kind.match_expression,
	.match_body,
	.match_branch,
	.match_patterns,
	.match_pattern,
	.range_expression,
]

fn Campaign.match_expression() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	depth := 1 + rand.intn(8)!
	mut builder := strings.new_builder(0)
	mut expected := []Kind{}
	for _ in 0 .. depth {
		pattern := match_sources[rand.intn(match_sources.len)!]
		builder.write_string('match value {')
		builder.write_string(ending)
		builder.write_string(pattern)
		builder.write_string(' {')
		builder.write_string(ending)
		expected << .match_expression
		expected << .match_body
		expected << .match_branch
		expected << .match_patterns
		expected << match_forms[pattern]
	}
	builder.write_string('consume()')
	builder.write_string(ending)
	for _ in 0 .. depth {
		builder.write_string('} else { fallback() } }')
		builder.write_string(ending)
		expected << .match_branch
	}
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.expression(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input }
	model.verify(parsed)
	model.deterministic(parsed)!
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it in match_structure) == expected, source
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
