module main

import modules.ast { Children, Function, Parameter }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.testkit.astmodel
import rand

fn Campaign.typed_views() ! {
	count := rand.intn(9)!
	foreign := rand.intn(2)! == 0
	types := ['int', '?string', '[]&Item', 'map[string]int', 'fn (int) bool']
	mut expected := []string{}
	mut parts := []string{}
	for index in 0 .. count {
		typ := types[rand.intn(types.len)!]
		expected << typ
		name := if foreign { '' } else { 'x${index}, y${index} ' }
		parts << name + typ
	}
	name := if foreign { 'C.call' } else { 'call' }
	result := ['int', '![]string', '?', ''][rand.intn(4)!]
	header := 'fn ${name}(${parts.join(', /*中😀*/ ')}) ${result}'
	source := if foreign { header } else { header + ' { nested := fn () {} }' }
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut functions := Children.new[Function](parsed.tree.root())
	function := functions.next() or { panic('missing generated function') }
	mut parameters := function.parameters()
	for index, typ in expected {
		parameter := parameters.next() or { panic('missing parameter') }
		Campaign.parameter(parameter, typ, index, foreign) or { panic(err) }
	}
	assert parameters.next() == none
	assert functions.next() == none
	model := astmodel.Model{parsed.tree}
	model.verify()
	changed := Campaign.mutate(source.bytes())!.bytestr()
	recovered := Parse.file(Lexed.new(changed))!
	recovery := astmodel.Model{recovered.tree}
	recovery.verify()
}

fn Campaign.parameter(parameter Parameter, typ string, index int,
	foreign bool) ? {
	assert parameter.typ()?.syntax.text().trim_space() == typ
	mut names := parameter.names()
	if foreign {
		assert names.next() == none
		return
	}
	assert names.next()?.text() == 'x${index}'
	assert names.next()?.text() == 'y${index}'
	assert names.next() == none
}
