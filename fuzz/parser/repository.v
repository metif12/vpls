module main

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
import rand

fn Campaign.repository_grammar() ! {
	count := 1 + rand.intn(8)!
	mut parameters := []string{}
	mut constraints := []string{}
	mut statements := []string{}
	for index in 0 .. count {
		constraint := if rand.intn(2)! == 0 { 'Numeric' } else { 'pkg.Named' }
		parameters << 'T${index} ${constraint}'
		constraints << constraint
		statements << 'v${index} := []u8{cap: ${index}} @[freed]'
	}
	ending := rand.element(source_line_endings)!
	head := parameters.join(', ')
	body := statements.join(ending)
	source := 'fn work[${head}]() {${ending}${body}${ending}}'
	input := Lexed.new(source)
	model := SyntaxModel{ input: input, entry: .file }
	parsed := model.check()!
	assert parsed.diagnostics.len == 0, source
	kinds := [Kind.type_constraint, .local_declaration]
	shape := Shape.new(parsed.tree, kinds)
	assert shape.texts[.type_constraint] == constraints
	assert shape.texts[.local_declaration] == statements
	Campaign.parse_mutation(source)!
}
