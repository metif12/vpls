module main

import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.resolve { TypeContext }
import modules.vfs { FileId }

fn (b Benchmark) run_type_contexts() ! {
	mut parameters := []string{cap: 1000}
	for slot in 0 .. 1000 {
		parameters << 'T${slot}'
	}
	deep := 'struct Root[T] { ' + 'next struct { '.repeat(1000) +
		'value T' + ' }'.repeat(1001)
	cases := {
		'plain':  'fn f(value int) {}'
		'member': 'interface Map[T, U] { apply[V](value T) V }'
		'wide':   'fn f[' + parameters.join(',') + ']() {}'
		'deep':   deep
	}
	for name, source in cases {
		b.measure_type_context(name, source)!
	}
}

fn (b Benchmark) measure_type_context(name string, source string) ! {
	parsed := EntryPoint.file.parse(Lexed.new(source))!
	mut registry := Registry{ file: FileId(1) }
	index := registry.revise(parsed.tree)
	owner := index.id(index.surface.items.len - 1)
	batch := if name in ['wide', 'deep'] { b.scaled(100) } else { b }
	mut sampling := Sampling{ batch: batch }
	mut checksum := 0
	for sampling.next() {
		context := TypeContext.from(index, owner) or { panic(name) }
		checksum += int(context.index.file)
	}
	sampling.report('type-contexts/${name}')
	println('type-contexts/${name} checksum=${checksum}')
}
