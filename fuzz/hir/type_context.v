module main

import modules.ast { Children }
import modules.hir { Surface, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeContext, World }
import modules.testkit.itemmodel
import modules.testkit.typebindingmodel { Model }
import modules.vfs { FileId }
import os
import rand

fn Campaign.type_contexts() ! {
	mut names := []string{}
	for slot in 0 .. rand.intn(12)! + 1 {
		names << 'T${slot}'
	}
	if rand.intn(2)! == 0 {
		names << '@map'
	}
	mut spellings := names.clone()
	escaped := rand.intn(names.len)!
	spellings[escaped] = '@' + spellings[escaped].trim_string_left('@')
	parameters := spellings.join(', ')
	mut source := 'interface Owner[${parameters}] { '
	source += 'convert[T0, Local](value T0) Local }'
	index := Campaign.resolve_index(1, source)!
	world := World.new([ModuleInput{'input', [index]}])!
	context := TypeContext.from(index, index.ids.last())!
	probe := '(' + names.join(',') + ', Local, int)'
	parsed := Parse.type_expression(Lexed.new(probe))!
	mut roots := Children.new[ast.TypeRef](parsed.tree.root())
	typ := roots.next() or { return error('missing generated type') }
	bindings := world.bind_types(context, TypeRefs.lower(typ))
	assert bindings.parameters.len() == names.len + 1
	assert bindings.builtins.len() == 1
	assert bindings.names.len() == 0
	first := bindings.parameters[0].target
	origin := context.parameter(first).origin or {
		return error('missing generated parameter origin')
	}
	assert origin.owner == index.ids.last()
	model := Model{world, {
		FileId(1): source
	}}
	model.verify(bindings)
	accepted, rejected := model.contexts(index)
	assert accepted == index.ids.len && rejected == 0
	mutated := Campaign.mutate(source.bytes())!.bytestr()
	Campaign.inspect_type_contexts(mutated)!
}

fn Campaign.inspect_type_contexts(source string) !(int, int) {
	parsed := Parse.file(Lexed.new(source))!
	model := itemmodel.Model{parsed.tree}
	surface := Surface.lower(parsed.tree)
	model.verify(surface)
	index := model.identities(surface)!
	world := World.new([ModuleInput{'input', [index]}])!
	bindings := Model{world, {
		index.file: source
	}}
	return bindings.contexts(index)
}

fn Campaign.type_context_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut accepted := 0
	mut rejected := 0
	for path in paths {
		source := os.read_file(path)!
		valid, invalid := Campaign.inspect_type_contexts(source)!
		accepted += valid
		rejected += invalid
		println('file\t${path}\t${valid}\t${invalid}')
	}
	println('files=${paths.len}; contexts=${accepted}; rejected=${rejected}')
}
