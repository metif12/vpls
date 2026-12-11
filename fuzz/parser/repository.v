module main

import modules.parser { Parse }
import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
import rand

fn Campaign.repository_grammar() !&Parse {
	count := 1 + rand.intn(8)!
	mut parameters := []string{}
	mut statements := []string{}
	for index in 0 .. count {
		constraint := if rand.intn(2)! == 0 { 'Numeric' } else { 'pkg.Named' }
		parameters << 'T${index} ${constraint}'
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
	kinds := [Kind.generic_parameter, .local_declaration]
	shape := Shape.new(parsed.tree, kinds)
	assert shape.texts[.generic_parameter] == parameters
	assert shape.texts[.local_declaration] == statements
	return parsed
}
