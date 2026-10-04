module main

import modules.ast { Children }
import modules.hir { Registry, Surface, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeContext, TypeStatus, World }
import modules.testkit.semantic { TypeBindingModel }
import modules.vfs { FileId }
import os
import rand

fn Campaign.type_bindings() ! {
	exported := rand.intn(2)! == 0
	prefix := if exported { 'pub ' } else { '' }
	external := if exported { TypeStatus.bound } else { TypeStatus.missing }
	library_source := '${prefix}struct External {}'
	client_source := 'import lib as api\nstruct Item {}\nconst value = 1'
	library := Campaign.resolve_index(1, library_source)!
	client := Campaign.resolve_index(2, client_source)!
	lib := ModuleInput{'lib', [library]}
	app := ModuleInput{'app', [client]}
	prelude := ModuleInput{'builtin', []}
	world := World.new([lib, app, prelude])!
	context := TypeContext.new(FileId(2), ['T'])!
	choices := ['int', '@T', 'Item', 'api.External', 'Absent', 'value']
	mut parameters := []string{}
	mut expected := []TypeStatus{}
	mut intrinsic := 0
	mut generic := 0
	for _ in 0 .. rand.intn(24)! + 1 {
		choice := rand.intn(choices.len)!
		parameters << '[]' + choices[choice]
		intrinsic += int(choice == 0)
		generic += int(choice == 1)
		status := match choice {
			0, 1 { continue }
			2 { TypeStatus.bound }
			3 { external }
			4 { TypeStatus.missing }
			else { TypeStatus.not_type }
		}
		expected << status
	}
	source := 'fn(' + parameters.join(', ') + ')'
	parsed := Parse.type_expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut roots := Children.new[ast.TypeRef](parsed.tree.root())
	typ := roots.next() or { return error('generated type has no root') }
	bindings := world.bind_types(context, TypeRefs.lower(typ))
	assert bindings.builtins.len() == intrinsic
	assert bindings.parameters.len() == generic
	assert bindings.names.len() == expected.len
	for slot, status in expected {
		actual := bindings.names[slot].target.status()
		assert actual == status
	}
	sources := {
		FileId(1): library_source
		FileId(2): client_source
	}
	model := TypeBindingModel{world, sources}
	model.verify(bindings)
	mutated := Campaign.mutate(source.bytes())!.bytestr()
	recovered := Parse.type_expression(Lexed.new(mutated))!
	model.tree(context, recovered.tree)
}

fn Campaign.type_binding_corpus(directory string) ! {
	mut paths := os.walk_ext(directory, '.v')
	paths << os.walk_ext(directory, '.vsh')
	paths.sort()
	if paths.len == 0 {
		return error('corpus contains no V sources')
	}
	mut roots := 0
	mut names := 0
	for path in paths {
		source := os.read_file(path)!
		parsed := Parse.file(Lexed.new(source))!
		mut registry := Registry.new(FileId(1))
		index := registry.update(Surface.lower(parsed.tree))!
		world := World.new([ModuleInput{'input', [index]}])!
		context := TypeContext.new(FileId(1), [])!
		model := TypeBindingModel{world, {
			FileId(1): source
		}}
		file_roots, file_names := model.tree(context, parsed.tree)
		roots += file_roots
		names += file_names
		println('file\t${path}\t${file_roots}\t${file_names}')
	}
	println('files=${paths.len}; roots=${roots}; names=${names}')
}
