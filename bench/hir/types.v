module main

import modules.ast { Children }
import modules.hir { HeaderRefs }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }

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
		parsed := EntryPoint.type_expression.parse(Lexed.new(source))!
		if parsed.diagnostics.len != 0 {
			panic('types: benchmark expectation failed')
		}
		mut roots := Children.new[ast.TypeRef](parsed.tree.root())
		typ := roots.next() or { return error('benchmark has no type root') }
		batch := if source.len >= 100 { b.scaled(100) } else { b }
		mut sampling := Sampling{ batch: batch }
		mut checksum := 0
		for sampling.next() {
			refs := HeaderRefs.lower(typ)
			checksum += refs.sites.len
		}
		sampling.report('type-refs/${name}')
		println('type-refs/${name} checksum=${checksum}')
	}
}
