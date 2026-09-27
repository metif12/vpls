module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.hir { Registry, Surface }
import modules.vfs { FileId }

fn (b Benchmark) run_items() ! {
	body := '{\n' + ' call(value)\n'.repeat(100) + '}\n'
	mut parts := []string{cap: 200}
	for index in 0 .. 200 {
		parts << 'fn f${index}(value int) int ' + body
	}
	source := parts.join('')
	file := Parse.file(Lexed.new(source))!
	assert file.diagnostics.len == 0
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut checksum := 0
	for sampling.next() {
		checksum += Surface.lower(file.tree).items.len
	}
	batch.report('items/cached-tree', sampling.elapsed[1..])
	surface := Surface.lower(file.tree)
	mut registry := Registry.new(FileId(0))
	mut matching := Sampling{ iterations: batch.iterations }
	for matching.next() {
		checksum += registry.update(surface)!.ids.len
	}
	batch.report('items/identity-matching', matching.elapsed[1..])
	println('items bytes=${source.len}; declarations=200; checksum=${checksum}')
}
