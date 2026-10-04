module main

import modules.hir { Registry, FileSource }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, World }
import modules.syntax { Tree }
import modules.vfs { FileId }
import strings

fn (b Benchmark) run_type_sources() ! {
	for size in [1, 1000] {
		mut content := strings.new_builder(size * 40)
		content.write_string('struct Item {}\n')
		for slot in 0 .. size {
			content.write_string('fn f${slot}[T](x T) Item {}\n')
		}
		text := content.str()
		parsed := Parse.file(Lexed.new(text))!
		mut registry := Registry.new(FileId(1))
		source := registry.source(parsed.tree)!
		world := World.new([ModuleInput{'app', [source.index]}])!
		b.measure_source(source, world, text, size)
		construction := Benchmark{int_max(1, b.iterations / 1000)}
		construction.measure_source_build(parsed.tree, size)!
	}
}

fn (b Benchmark) measure_source(source &FileSource, world &World,
	text string, size int) {
	points := {
		'item':      text.last_index('Item') or { panic('missing Item') }
		'parameter': text.last_index('T') or { panic('missing T') }
		'miss':      text.len - 1
	}
	for name, offset in points {
		mut sampling := Sampling{ iterations: b.iterations }
		mut checksum := 0
		for sampling.next() {
			fragment := source.at(offset) or { continue }
			refs := fragment.references
			checksum += refs.origin(refs.root()).end
		}
		b.report('type-source/${size}/${name}', sampling.elapsed[1..])
		println('type-source/${size}/${name} checksum=${checksum}')
		b.measure_source_binding(source, world, offset, '${size}/${name}')
	}
}

fn (b Benchmark) measure_source_binding(source &FileSource, world &World,
	offset int, name string) {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := 0
	for sampling.next() {
		bindings := world.bind_at(source, offset) or { continue }
		link := bindings.definition_at(offset) or { continue }
		checksum += link.target.selection.end
	}
	b.report('type-source-bind/${name}', sampling.elapsed[1..])
	println('type-source-bind/${name} checksum=${checksum}')
}

fn (b Benchmark) measure_source_build(tree &Tree, size int) ! {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := 0
	for sampling.next() {
		mut registry := Registry.new(FileId(1))
		source := registry.source(tree)!
		checksum += source.index.ids.len
	}
	b.report('type-source-build/${size}', sampling.elapsed[1..])
	println('type-source-build/${size} checksum=${checksum}')
}
