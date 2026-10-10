module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { Store }
import strings

fn (b Benchmark) run_type_definitions() ! {
	for size in [10, 1000] {
		b.type_definition_size(size)!
		b.external_type_definition(size)!
	}
}

fn (b Benchmark) type_definition_size(size int) ! {
	mut text := strings.new_builder(size * 32)
	text.write_string('struct Row {}\nfn f(input Row) {\n')
	for slot in 0 .. size {
		text.write_string('local${slot} := input\n')
	}
	text.write_string('use(local${size - 1})\n}')
	content := text.str()
	mut store := Store.new()
	id := store.open('untitled:type-bench', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	points := {
		'type':      content.index('Row') or { panic('Row') }
		'parameter': content.index('input Row') or { panic('input') }
		'local':     content.last_index('local') or { panic('local') }
	}
	for name, offset in points {
		mut sampling := Sampling{ iterations: b.iterations }
		mut checksum := u64(0)
		for sampling.next() {
			link := snapshot.type_definition(id, offset) or { panic(name) }
			checksum += u64(link.target.selection.start)
		}
		label := 'type-definition/${size}/${name}'
		b.report(label, sampling.elapsed[1..])
		println('${label} checksum=${checksum}')
	}
}

fn (b Benchmark) external_type_definition(size int) ! {
	mut store := Store.new()
	mut text := strings.new_builder(size * 64)
	declarations := 'pub struct Item {}\npub struct Box { pub: item Item }\n'
	text.write_string(declarations)
	for slot in 0 .. size {
		signature := 'fn unused${slot}() int'
		text.write_string('${signature} { value := ${slot}\nreturn value }\n')
	}
	library := text.str()
	content := 'import lib\nfn f(box lib.Box) lib.Item { return box.item }'
	lib := store.set_disk('file:///lib.v', library)!
	app := store.open('untitled:external-type', 1, content)!
	mut lib_registry := Registry.new(lib)
	mut app_registry := Registry.new(app)
	lib_view := store.view(lib)!
	app_view := store.view(app)!
	dependency := File.new(lib_view.text)!.source(lib_view, mut lib_registry)!
	source := File.new(app_view.text)!.source(app_view, mut app_registry)!
	inputs := [
		Module[Source]{'lib', [dependency]},
		Module[Source]{'app', [source]},
	]
	snapshot := Project.new(app_view.revision, inputs)!
	point := content.last_index('item') or { panic('missing member') }
	expected := library.index('Item') or { panic('missing declaration') }
	batch := Benchmark{int_max(1, b.iterations / 100)}
	mut sampling := Sampling{ iterations: batch.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		link := snapshot.type_definition(app, point) or {
			panic('missing type')
		}
		assert link.target.symbol.owner.file == lib
		assert link.target.selection.start == expected
		checksum += u64(link.target.selection.end)
	}
	label := 'type-definition/${size}/external-member'
	batch.report(label, sampling.elapsed[1..])
	println('${label} checksum=${checksum}')
}
