module main

import modules.project { Module }
import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.vfs { FileId }

fn (b Benchmark) run_resolve() ! {
	mut parts := []string{cap: 2000}
	for index in 0 .. 2000 {
		parts << 'pub fn item${index}() {}'
	}
	parsed := EntryPoint.file.parse(Lexed.new(parts.join('\n')))!
	mut registry := Registry{ file: FileId(1) }
	library := registry.revise(parsed.tree)
	imported := Lexed.new('import lib as api { item1000 }')
	client := EntryPoint.file.parse(imported)!
	mut client_registry := Registry{ file: FileId(2) }
	input := client_registry.revise(client.tree)
	lib := Module[&hir.Index]{'lib', [library]}
	app := Module[&hir.Index]{'app', [input]}
	inputs := [lib, app]
	mut building := Sampling{ batch: b.scaled(100) }
	mut checksum := 0
	for building.next() {
		world := World.new(inputs, none)!
		found := world.lookup(FileId(1), 'item1000')
		checksum += int(found is resolve.Definition)
	}
	building.report('resolve/build-2000-declarations')
	world := World.new(inputs, none)!
	mut sampling := Sampling{ batch: b }
	for sampling.next() {
		found := world.lookup(FileId(2), 'item1000')
		checksum += int(found is resolve.Definition)
		qualified := world.qualified(FileId(2), 'api', 'item1000')
		checksum += int(qualified is resolve.Definition)
	}
	sampling.report('resolve/selective+qualified')
	println('resolve declarations=2000; checksum=${checksum}')
}
