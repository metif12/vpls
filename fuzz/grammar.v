module main

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const grammar_openings = [
	'Item{value: ',
	'[',
	'map[string]Item{"key": ',
	'$if debug { ',
	'$match T { int { ',
	'Box[Item]{value: ',
	'fn (int) { return ',
	'sql db { select from Item where id == ',
	'asm amd64 { nop ; =r (',
	'fn [capture, mut total] () int { return ',
]

const grammar_closings = [
	'}',
	']',
	'}',
	'} $else { 0 }',
	'} $else { 0 } }',
	'}',
	'}',
	'}',
	') }',
	'}',
]

const grammar_kinds = [
	Kind.struct_expression,
	.array_literal,
	.map_expression,
	.comptime_if,
	.match_expression,
	.bracket_application,
	.function_expression,
	.sql_expression,
	.asm_constraint,
	.function_expression,
]

fn Campaign.grammar_expression() ! {
	depth := 1 + rand.intn(12)!
	mut source := strings.new_builder(256)
	mut choices := []int{cap: depth}
	mut counts := map[Kind]int{}
	for _ in 0 .. depth {
		choice := rand.intn(grammar_openings.len)!
		source.write_string(grammar_openings[choice])
		choices << choice
		counts[grammar_kinds[choice]]++
	}
	counts[.struct_expression] += counts[.bracket_application]
	source.write_string('value')
	for choices.len > 0 {
		source.write_string(grammar_closings[choices.pop()])
	}
	input := Lexed.new(source.str())
	model := SyntaxModel{ input: input }
	parsed := model.check()!
	assert parsed.diagnostics.len == 0, input.source
	shape := Shape.new(parsed.tree, [])
	for kind, count in counts {
		actual := shape.kinds.filter(it == kind).len
		assert actual == count, '${kind}: ${input.source}'
	}
	mutated := Campaign.mutate(input.source.bytes())!
	Campaign.parse_source(Lexed.new(mutated.bytestr()))!
}
