module main

import modules.hir { Registry, Surface }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, World }
import modules.vfs { FileId }

fn (b Benchmark) run_resolve() ! {
	mut parts := []string{cap: 2000}
	for index in 0 .. 2000 {
		parts << 'pub fn item${index}() {}'
	}
	parsed := Parse.file(Lexed.new(parts.join('\n')))!
	mut registry := Registry.new(FileId(1))
	library := registry.update(Surface.lower(parsed.tree))!
	client := Parse.file(Lexed.new('import lib as api { item1000 }'))!
	mut client_registry := Registry.new(FileId(2))
	input := client_registry.update(Surface.lower(client.tree))!
	lib := ModuleInput{'lib', [library]}
	app := ModuleInput{'app', [input]}
	inputs := [lib, app]
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut building := Sampling{ iterations: batch.iterations }
	mut checksum := 0
	for building.next() {
		world := World.new(inputs)!
		checksum += world.lookup(FileId(1), 'item1000').definitions.len
	}
	batch.report('resolve/build-2000-declarations', building.elapsed[1..])
	world := World.new(inputs)!
	mut sampling := Sampling{ iterations: b.iterations }
	for sampling.next() {
		checksum += world.lookup(FileId(2), 'item1000').definitions.len
		qualified := world.qualified(FileId(2), 'api', 'item1000')
		checksum += qualified.definitions.len
	}
	b.report('resolve/selective+qualified', sampling.elapsed[1..])
	println('resolve declarations=2000; checksum=${checksum}')
}
