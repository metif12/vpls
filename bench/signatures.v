module main

import modules.ast { Children, Function }
import modules.hir { TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }

fn (b Benchmark) run_signatures() ! {
	mut names := []string{cap: 1000}
	for slot in 0 .. 1000 {
		names << 'value${slot}'
	}
	group := names.join(', ') + ' map[string][]Item'
	deep := 'fn(value '.repeat(1000) + 'int' + ')'.repeat(1000)
	body := ' local := fn(value Hidden) {}\n'.repeat(20000)
	cases := {
		'method': 'fn (mut b Box[T]) f[T](a, b T, flag bool) ![]T {}'
		'group':  'fn f(' + group + ') {}'
		'deep':   'fn f(left, right ' + deep + ') {}'
		'body':   'fn f(value int) bool { ' + body + ' }'
	}
	for name, source in cases {
		parsed := Parse.file(Lexed.new(source))!
		mut functions := Children.new[Function](parsed.tree.root())
		function := functions.next() or { return error('missing signature') }
		iterations := if name in ['group', 'deep'] {
			int_max(1, b.iterations / 100)
		} else {
			b.iterations
		}
		batch := Benchmark{iterations}
		mut sampling := Sampling{ iterations: iterations }
		mut checksum := 0
		for sampling.next() {
			refs := TypeRefs.lower(function)
			checksum += refs.origin(refs.root()).end
		}
		batch.report('signatures/${name}', sampling.elapsed[1..])
		println('signatures/${name} checksum=${checksum}')
	}
}
