module main

import modules.ast { Children }
import modules.hir { Registry, Surface, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeContext, World }
import modules.vfs { FileId }

fn (b Benchmark) run_type_bindings() ! {
	parsed := Parse.file(Lexed.new('struct Item {}'))!
	mut registry := Registry.new(FileId(1))
	index := registry.update(Surface.lower(parsed.tree))!
	world := World.new([ModuleInput{'app', [index]}])!
	context := TypeContext.new(FileId(1), ['T'])!
	cases := {
		'signature': 'fn(T, []Item, map[string]Item) !int'
		'wide':      'fn(' + 'Item, '.repeat(999) + 'Item)'
	}
	for name, source in cases {
		typed := Parse.type_expression(Lexed.new(source))!
		mut roots := Children.new[ast.TypeRef](typed.tree.root())
		typ := roots.next() or { return error('benchmark has no type root') }
		refs := TypeRefs.lower(typ)
		mut iterations := b.iterations
		if source.len > 100 {
			iterations /= 100
		}
		batch := Benchmark{int_max(1, iterations)}
		mut sampling := Sampling{ iterations: batch.iterations }
		mut checksum := 0
		for sampling.next() {
			bindings := world.bind_types(context, refs)
			checksum += bindings.names.len()
		}
		batch.report('type-bindings/${name}', sampling.elapsed[1..])
		println('type-bindings/${name} checksum=${checksum}')
	}
}
