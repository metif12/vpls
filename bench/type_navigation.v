module main

import modules.ast { Children }
import modules.hir { Registry, Surface, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeBindings, TypeContext, World }
import modules.vfs { FileId }

fn (b Benchmark) run_type_navigation() ! {
	parsed := Parse.file(Lexed.new('struct Item {}\nfn owner[T]() {}'))!
	mut registry := Registry.new(FileId(1))
	index := registry.update(Surface.lower(parsed.tree))!
	world := World.new([ModuleInput{'app', [index]}])!
	context := TypeContext.from(index, index.ids.last())!
	group := '[]Item, T, int'
	for size in [1, 1000] {
		parameters := (group + ', ').repeat(size - 1) + group
		source := 'fn(${parameters})'
		typed := Parse.type_expression(Lexed.new(source))!
		mut roots := Children.new[ast.TypeRef](typed.tree.root())
		typ := roots.next() or { return error('missing navigation input') }
		refs := TypeRefs.lower(typ)
		bindings := world.bind_types(context, refs)
		b.measure_navigation(bindings, size)
		b.measure_hits(bindings, source, size)
	}
}

fn (b Benchmark) measure_navigation(bindings &TypeBindings, size int) {
	queries := {
		'declaration': bindings.names[size - 1].reference
		'parameter':   bindings.parameters[size - 1].reference
		'structural':  bindings.references.root()
	}
	for name, reference in queries {
		mut sampling := Sampling{ iterations: b.iterations }
		mut checksum := 0
		for sampling.next() {
			target := bindings.target(reference) or { continue }
			checksum += target.selection.end
		}
		b.report('navigation/${size}/${name}', sampling.elapsed[1..])
		println('navigation/${size}/${name} checksum=${checksum}')
	}
}

fn (b Benchmark) measure_hits(bindings &TypeBindings, source string, size int) {
	item := source.last_index('Item') or { panic('missing benchmark type') }
	parameter := source.last_index('T') or { panic('missing parameter type') }
	points := {
		'declaration': item
		'parameter':   parameter
		'punctuation': source.len - 1
	}
	for name, offset in points {
		mut sampling := Sampling{ iterations: b.iterations }
		mut checksum := 0
		for sampling.next() {
			link := bindings.definition_at(offset) or { continue }
			checksum += link.target.selection.end
		}
		b.report('type-hits/${size}/${name}', sampling.elapsed[1..])
		println('type-hits/${size}/${name} checksum=${checksum}')
	}
}
