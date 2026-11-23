module main

import modules.project { Module }
import modules.hir { Registry }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.testkit.semantic { TypeBindingModel }
import modules.vfs { FileId }
import os
import rand

fn Campaign.type_bindings() ! {
	exported := rand.intn(2)! == 0
	prefix := if exported { 'pub ' } else { '' }
	library_source := '${prefix}struct External {}'
	choices := ['int', '@T', 'Item', 'api.External', 'Absent', 'value']
	mut expected := map[int]bool{}
	header := 'import lib as api\nstruct Item {}\nconst value = 1\n'
	mut source := header + 'fn owner[T]('
	for slot in 0 .. rand.intn(24)! + 1 {
		if slot > 0 { source += ', ' }
		choice := rand.intn(choices.len)!
		name := choices[choice]
		source += 'value${slot} []'
		point := source.len + name.index_u8(`.`) + 1
		expected[point] = choice in [1, 2] || (choice == 3 && exported)
		source += name
	}
	source += ') {}'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	mut registry := Registry{ file: FileId(2) }
	client := registry.source(parsed.tree)!
	library := Campaign.resolve_index(1, library_source)!
	lib := Module[&hir.Index]{'lib', [library]}
	app := Module[&hir.Index]{'app', [client.index]}
	world := World.new([lib, app], none)!
	bindings := world.bind_source(client)!
	for point, found in expected {
		assert (bindings.definition_at(point) != none) == found, source
	}
	sources := {
		FileId(1): library_source
		FileId(2): source
	}
	model := TypeBindingModel{world, sources}
	model.verify(client) or { return error(@FN) }
	mutated := Campaign.mutate(source)!
	recovered := EntryPoint.file.source(mutated)!
	updated := registry.source(recovered.tree)!
	replacement := Module[&hir.Index]{'app', [updated.index]}
	revised := World.new([lib, replacement], world)!
	updated_sources := {
		FileId(1): library_source
		FileId(2): mutated
	}
	changed := TypeBindingModel{revised, updated_sources}
	changed.verify(updated) or { return error(@FN) }
}

fn (paths Corpus) type_bindings() ! {
	mut total_names := 0
	for path in paths {
		text := os.read_file(path)!
		parsed := EntryPoint.file.source(text)!
		mut registry := Registry{ file: FileId(1) }
		source := registry.source(parsed.tree)!
		world := World.new([Module[&hir.Index]{'input', [source.index]}], none)!
		model := TypeBindingModel{world, {
			FileId(1): text
		}}
		names := model.verify(source) or { return error(@FN) }
		total_names += names
		println('file\t${path}\t${names}')
	}
	println('files=${paths.len}; names=${total_names}')
}
