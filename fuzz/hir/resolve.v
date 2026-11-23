module main

import modules.project { Module }
import modules.hir { Index, Registry }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.testkit.semantic { ResolveModel }
import modules.vfs { FileId }
import os
import rand

fn Campaign.resolve_index(file int, source string) !&Index {
	parsed := EntryPoint.file.source(source)!
	mut registry := Registry{ file: FileId(file) }
	return registry.revise(parsed.tree)
}

fn Campaign.module_resolution() ! {
	count := rand.intn(12)! + 1
	mut declarations := []string{}
	mut names := []string{}
	mut exported := []bool{}
	for index in 0 .. count {
		visible := rand.intn(2)! == 0
		prefix := if visible { 'pub ' } else { '' }
		name := 'value${index}'
		declarations << '${prefix}fn ${name}() {}'
		names << name
		exported << visible
	}
	library := Campaign.resolve_index(1, declarations.join('\n'))!
	source := 'import nested.lib as api { ${names.join(', ')} }\nfn local() {}'
	client := Campaign.resolve_index(2, source)!
	sibling := Campaign.resolve_index(3, 'fn sibling() {}')!
	lib := Module[&hir.Index]{'nested.lib', [library]}
	app := Module[&hir.Index]{'app', [client, sibling]}
	world := World.new([lib, app], none)!
	for slot, name in names {
		qualified := world.qualified(FileId(2), 'api', name)
		selected := world.lookup(FileId(2), name)
		assert qualified != resolve.incomplete_scope
		assert selected != resolve.incomplete_scope
		assert (qualified is resolve.Definition) == exported[slot]
		assert selected == qualified
		assert world.lookup(FileId(3), name) == resolve.missing_name
		assert world.lookup(FileId(1), name) is resolve.Definition
	}
	assert world.lookup(FileId(3), 'local') is resolve.Definition
	missing := World.new([app], none)!
	assert missing.lookup(FileId(2), names[0]) == resolve.incomplete_scope
	mutated := Campaign.mutate(source)!
	recovered := Campaign.resolve_index(4, mutated)!
	broken := Module[&hir.Index]{'broken', [recovered]}
	changed := World.new([broken], none)!
	model := ResolveModel{recovered, changed, mutated}
	model.verify() or { return error(@FN) }
}

fn (paths Corpus) definitions() ! {
	mut count := 0
	for path in paths {
		source := os.read_file(path)!
		index := Campaign.resolve_index(0, source)!
		input := Module[&hir.Index]{path, [index]}
		world := World.new([input], none)!
		model := ResolveModel{index, world, source}
		count += model.verify() or { return error(@FN) }
		println('file\t${path}')
	}
	println('files=${paths.len}; definitions=${count}')
}
