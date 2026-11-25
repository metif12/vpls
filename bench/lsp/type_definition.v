module main

import modules.analysis { Project, Source }
import modules.testkit.semantic
import modules.project { Module }
import modules.vfs { Store }
import strings

fn (b Benchmark) run_type_definitions() ! {
	for size in [10, 1000] {
		b.type_definition_size(size)!
		b.type_definition_chain(size)!
		b.external_type_definition(size)!
		b.interface_lookup(size)!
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
	snapshot, id := semantic.single_file(content)!
	points := {
		'type':      content.index('Row') or { panic('Row') }
		'parameter': content.index('input Row') or { panic('input') }
		'local':     content.last_index('local') or { panic('local') }
	}
	for name, offset in points {
		label := 'type-definition/${size}/${name}'
		b.measure_type_definition(snapshot, id, offset, label)
	}
}

fn (b Benchmark) measure_type_definition(snapshot &Project, id vfs.FileId,
	offset int, label string) {
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		link := snapshot.type_definition(id, offset) or { panic(label) }
		checksum += u64(link.target.selection.start)
	}
	sampling.report(label)
	println('${label} checksum=${checksum}')
}

fn (b Benchmark) external_type_definition(size int) ! {
	mut store := &Store{}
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
	mut lib_registry := analysis.Files.new(store)
	mut app_registry := analysis.Files.new(store)
	lib_view := store.view(lib)!
	app_view := store.view(app)!
	dependency := lib_registry.source(lib_view)!
	source := app_registry.source(app_view)!
	inputs := [
		Module[Source]{'lib', [dependency]},
		Module[Source]{'app', [source]},
	]
	snapshot := Project.new(app_view.revision, inputs, none)!
	point := content.last_index('item') or { panic('missing member') }
	expected := library.index('Item') or { panic('missing declaration') }
	mut sampling := Sampling{ batch: b.scaled(100) }
	mut checksum := u64(0)
	for sampling.next() {
		link := snapshot.type_definition(app, point) or {
			panic('missing type')
		}
		if link.target.symbol.owner.file != lib {
			panic('type_definition: benchmark expectation failed')
		}
		if link.target.selection.start != expected {
			panic('type_definition: benchmark expectation failed')
		}
		checksum += u64(link.target.selection.end)
	}
	label := 'type-definition/${size}/external-member'
	sampling.report(label)
	println('${label} checksum=${checksum}')
}

fn (b Benchmark) type_definition_chain(size int) ! {
	mut lines := ['struct Row {}', 'fn f(input Row) {']
	for slot in 0 .. size {
		previous := if slot == 0 { 'input' } else { 'local${slot - 1}' }
		lines << 'local${slot} := ${previous}'
	}
	name := 'local${size - 1}'
	lines << 'use(${name}) }'
	content := lines.join('\n')
	snapshot, id := semantic.single_file(content)!
	point := content.last_index(name) or { panic('missing local') }
	expected := content.index('Row') or { panic('missing type') }
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		link := snapshot.type_definition(id, point) or { panic('missing type') }
		offset := link.target.selection.start
		if offset != expected { panic('incorrect type') }
		checksum += u64(offset)
	}
	sampling.report('type-definition/${size}/local-chain')
	println('type-definition/${size}/local-chain checksum=${checksum}')
}

fn (b Benchmark) interface_lookup(size int) ! {
	mut text := strings.new_builder(size * 32)
	text.write_string('interface Reader { read() int }\n')
	for slot in 0 .. size {
		text.write_string('struct Other${slot} { label string }\n')
	}
	expected := text.len + 'struct '.len
	text.write_string('struct Value {}\nfn (v Value) read() int { return 1 }')
	snapshot, id := semantic.single_file(text.str())!
	point := 'interface '.len
	label := 'implementation/${size}/indexed'
	mut sampling := Sampling{ batch: b }
	for sampling.next() {
		query := snapshot.implementation_at(id, point) or { panic(label) }
		targets := snapshot.implementations(query)!
		if targets.len != 1 { return error('expected one implementation') }
		hit := snapshot.declaration(targets[0]) or { return error(label) }
		offset := hit.target.selection.start
		if offset != expected { return error('wrong target') }
	}
	sampling.report(label)
}
