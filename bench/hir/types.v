module main

import modules.ast { Children }
import modules.hir { TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }

fn (b Benchmark) run_type_refs() ! {
	mut parameters := []string{cap: 1000}
	for index in 0 .. 1000 {
		parameters << 'p${index} map[string][]Item'
	}
	signature := 'fn(mut State, map[string][]Item, fn(int) !bool) ?Item'
	cases := {
		'signature':       signature
		'spaced-name':     'pkg /*a*/ . /*b*/ @Item'
		'2000-arrays':     '[]'.repeat(2000) + 'Item'
		'1000-parameters': 'fn(' + parameters.join(', ') + ') !Item'
	}
	for name, source in cases {
		parsed := Parse.type_expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0
		mut roots := Children.new[ast.TypeRef](parsed.tree.root())
		typ := roots.next() or { return error('benchmark has no type root') }
		mut iterations := b.iterations
		if source.len >= 100 {
			iterations /= 100
		}
		batch := Benchmark{int_max(1, iterations)}
		mut sampling := Sampling{ iterations: batch.iterations }
		mut checksum := 0
		for sampling.next() {
			refs := TypeRefs.lower(typ)
			checksum += refs.origin(refs.root()).end
		}
		batch.report('type-refs/${name}', sampling.elapsed[1..])
		println('type-refs/${name} checksum=${checksum}')
	}
}
