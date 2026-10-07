module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { Store }
import strings

fn (b Benchmark) run_type_definitions() ! {
	for size in [10, 1000] {
		b.type_definition_size(size)!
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
