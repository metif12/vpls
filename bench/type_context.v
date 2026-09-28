module main

import modules.hir { Registry, Surface }
import modules.lexer { Lexed }
import modules.parser { Parse }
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
		parsed := Parse.file(Lexed.new(source))!
		mut registry := Registry.new(FileId(1))
		index := registry.update(Surface.lower(parsed.tree))!
		owner := index.ids.last()
		iterations := if name in ['wide', 'deep'] {
			int_max(1, b.iterations / 100)
		} else {
			b.iterations
		}
		batch := Benchmark{iterations}
		mut sampling := Sampling{ iterations: iterations }
		mut checksum := 0
		for sampling.next() {
			context := TypeContext.from(index, owner)!
			checksum += int(context.file)
		}
		batch.report('type-contexts/${name}', sampling.elapsed[1..])
		println('type-contexts/${name} checksum=${checksum}')
	}
}
