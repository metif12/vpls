module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.testkit.syntax { SyntaxModel }
import rand

fn Campaign.parse_source(input &Lexed) ! {
	for entry in [EntryPoint.expression, .type_expression, .file]! {
		model := SyntaxModel{ input: input, entry: entry }
		model.check()!
	}
}

fn Campaign.parse_mutation(source string) ! {
	mutated := Campaign.mutate(source)!
	Campaign.parse_source(Lexed.new(mutated))!
}

fn Campaign.product(mut parts []string) !i64 {
	count := 1 + rand.intn(4)!
	first := rand.intn(10)!
	parts << first.str()
	mut product := i64(first)
	for _ in 1 .. count {
		parts << ' /* product */ * '
		value := rand.intn(10)!
		parts << value.str()
		product *= value
	}
	return product
}

fn Campaign.expression() ! {
	count := 1 + rand.intn(6)!
	mut parts := []string{}
	mut expected := Campaign.product(mut parts)!
	for _ in 1 .. count {
		sign := if rand.intn(2)! == 0 { i64(1) } else { i64(-1) }
		parts << if sign == 1 { ' + ' } else { ' - ' }
		product := Campaign.product(mut parts)!
		expected += sign * product
	}
	input := Lexed.new(parts.join(''))
	parsed := EntryPoint.expression.parse(input)!
	assert parsed.diagnostics.len == 0
	actual := SyntaxModel.evaluate(parsed.tree.root()) or {
		return error('${err}; source=${input.source}')
	}
	assert actual == expected
	SyntaxModel{ input: input }.verify(parsed)
}
