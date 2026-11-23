module main

import modules.ast { Children, Function, Parameter }
import modules.parser { EntryPoint }
import modules.testkit.syntax { AstModel }
import os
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
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	mut functions := Children.new[Function](parsed.tree.root())
	function := functions.next() or { panic('missing generated function') }
	mut parameters := function.parameters()
	for index, typ in expected {
		parameter := parameters.next() or { panic('missing parameter') }
		assert Campaign.parameter(parameter, typ, index, foreign) != none
	}
	assert parameters.next() == none
	assert functions.next() == none
	model := AstModel{parsed.tree}
	model.verify()
	changed := Campaign.mutate(source)!
	recovered := EntryPoint.file.source(changed)!
	recovery := AstModel{recovered.tree}
	recovery.verify()
}

fn Campaign.parameter(parameter Parameter, typ string, index int,
	foreign bool) ? {
	assert parameter.typ()?.syntax.text().trim_space() == typ
	mut names := ast.Children.new[ast.Name](parameter.syntax)
	if foreign {
		assert names.next() == none
		return
	}
	assert names.next()?.text() == 'x${index}'
	assert names.next()?.text() == 'y${index}'
	assert names.next() == none
}

fn (paths Corpus) ast() ! {
	mut total := 0
	for path in paths {
		parsed := EntryPoint.file.source(os.read_file(path)!)!
		model := AstModel{parsed.tree}
		count := model.verify()
		total += count
		println('file\t${path}\t${count}')
	}
	println('files=${paths.len}; functions=${total}')
}
