module main

import modules.ast { Children, Function }
import modules.hir { HeaderRefs }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }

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
		parsed := EntryPoint.file.parse(Lexed.new(source))!
		mut functions := Children.new[Function](parsed.tree.root())
		function := functions.next() or { return error('missing signature') }
		batch := if name in ['group', 'deep'] { b.scaled(100) } else { b }
		mut sampling := Sampling{ batch: batch }
		mut checksum := 0
		for sampling.next() {
			refs := HeaderRefs.lower(function)
			checksum += refs.sites.len
		}
		sampling.report('signatures/${name}')
		println('signatures/${name} checksum=${checksum}')
	}
}
