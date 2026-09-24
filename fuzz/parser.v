module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import rand
import tests.support.syntaxmodel { SyntaxModel }

fn Campaign.parse_source(input &Lexed) ! {
	parsed := Parse.expression(input)!
	model := SyntaxModel{input}
	model.verify(parsed)
	model.deterministic(parsed)!
}

fn Campaign.expression() ! {
	mut parts := []string{}
	mut expected := i64(0)
	mut sign := i64(1)
	for term in 0 .. 1 + rand.intn(6)! {
		if term > 0 {
			sign = if rand.intn(2)! == 0 { i64(1) } else { i64(-1) }
			parts << if sign == 1 { ' + ' } else { ' - ' }
		}
		mut product := i64(1)
		for factor in 0 .. 1 + rand.intn(4)! {
			if factor > 0 {
				parts << ' /* product */ * '
			}
			value := rand.intn(10)!
			parts << value.str()
			product *= value
		}
		expected += sign * product
	}
	input := Lexed.new(parts.join(''))
	parsed := Parse.expression(input)!
	assert parsed.diagnostics.len == 0
	assert SyntaxModel.evaluate(parsed.tree.root())! == expected
	SyntaxModel{input}.verify(parsed)
}
