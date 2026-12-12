module main

import modules.hir { Surface }
import modules.lexer { Lexed }
import modules.parser { EntryPoint, Parse }
import modules.testkit.syntax { SyntaxModel }
import rand

fn Campaign.parse_source(input &Lexed) ! {
	for entry in [EntryPoint.expression, .type_expression, .file]! {
		model := SyntaxModel{ input: input, entry: entry }
		parsed := model.check()!
		if entry != .file { continue }
		outline := EntryPoint.declarations.parse(input)!
		revision := Revision{parsed, Surface.lower(parsed.tree)}
		revision.inspect(outline) or {
			return EditSequence.save(entry, [input.source], err)
		}
	}
}

type SyntaxGenerator = fn () !&Parse

const syntax_generators = [
	SyntaxGenerator(Campaign.type_expression),
	Campaign.source_file,
	Campaign.control_flow,
	Campaign.match_expression,
	Campaign.effect_statements,
	Campaign.handler_expression,
	Campaign.function_expression,
	Campaign.global_declarations,
	Campaign.attributed_declarations,
	Campaign.member_attributes,
	runtime_expressions.generate,
	Campaign.extended_declarations,
	nested_expressions.generate,
	Campaign.repository_grammar,
]

fn (mut f Fragments) generate() ! {
	for generate in syntax_generators {
		parsed := generate()!
		source := f.edit(parsed.tree)!
		Campaign.parse_source(Lexed.new(source))!
	}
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
