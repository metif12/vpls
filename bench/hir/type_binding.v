module main

import modules.project { Module }
import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.vfs { FileId }
import strings

fn (b Benchmark) run_type_bindings() ! {
	for size in [1, 1000] {
		b.measure_type_bindings(size)!
	}
}

fn (b Benchmark) measure_type_bindings(size int) ! {
	mut content := strings.new_builder(size * 40)
	content.write_string('struct Item {}\nfn owner[T](')
	for slot in 0 .. size {
		if slot > 0 {
			content.write_string(', ')
		}
		content.write_string('item${slot} []Item, value${slot} T')
	}
	content.write_string(') {}')
	text := content.str()
	parsed := EntryPoint.file.parse(Lexed.new(text))!
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	batch := b.scaled(1000)
	mut building := Sampling{ batch: batch }
	mut checksum := 0
	for building.next() {
		mut fresh := Registry{ file: FileId(1) }
		checksum += fresh.source(parsed.tree)!.fragments.len
	}
	building.report('source-types/${size}/build')
	mut binding := Sampling{ batch: batch }
	for binding.next() {
		checksum += world.bind_source(source)!.names.len()
	}
	binding.report('source-types/${size}/bind')
	bound := world.bind_source(source)!
	points := {
		'declaration': text.last_index('Item') or { panic('missing Item') }
		'parameter':   text.last_index('T') or { panic('missing T') }
		'punctuation': text.len - 1
	}
	for name, point in points {
		label := 'source-types/${size}/${name}'
		checksum += b.binding_lookup(bound, point, label)
	}
	if checksum == 0 { panic('type binding benchmark produced no result') }
	println('source-types/${size} checksum=${checksum}')
}

fn (b Benchmark) binding_lookup(bound &resolve.SourceBindings, point int, label string) int {
	mut checksum := 0
	mut sampling := Sampling{ batch: b }
	for sampling.next() {
		link := bound.definition_at(point) or { continue }
		checksum += link.target.selection.end
	}
	sampling.report(label)
	return checksum
}
