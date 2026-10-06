module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { FileId, Store }
import modules.lsp { MarkupContent }
import strings

fn (b Benchmark) run_hovers() ! {
	for size in [10, 1000] {
		b.hover_size(size)!
	}
}

fn (b Benchmark) hover_size(size int) ! {
	mut content := strings.new_builder(size * 90)
	for index in 0 .. size {
		content.write_string('// Documentation 中😀.\n')
		signature := 'fn read_${index}[T](value T) T'
		content.write_string(signature + ' { return value }\n')
	}
	text := content.str()
	mut store := Store.new()
	id := store.open('untitled:hover-bench', 1, text)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	declaration := text.last_index('read_') or { panic('missing declaration') }
	local := text.last_index('value') or { panic('missing local') }
	b.hover_query(snapshot, id, declaration, 'hover/${size}/declaration')
	b.hover_query(snapshot, id, local, 'hover/${size}/local')
	construction := Benchmark{int_max(1, b.iterations / 1000)}
	mut sampling := Sampling{ iterations: construction.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		mut next := Registry.new(id)
		updated := file.source(view, mut next)!
		modules := [Module[Source]{'app', [updated]}]
		built := Project.new(view.revision, modules)!
		checksum += built.revision
	}
	construction.report('hover/${size}/build', sampling.elapsed[1..])
	println('hover/${size}/build checksum=${checksum}')
}

fn (b Benchmark) hover_query(snapshot &Project, file FileId,
	offset int, label string) {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		hover := snapshot.hover(file, offset) or { panic('missing hover') }
		checksum += u64(hover.range.start)
	}
	b.report('${label}/lookup', sampling.elapsed[1..])
	println('${label}/lookup checksum=${checksum}')
	sampling = Sampling{ iterations: b.iterations }
	for sampling.next() {
		hover := snapshot.hover(file, offset) or { panic('missing hover') }
		markup := MarkupContent.new(.markdown, hover.signature(),
			hover.documentation())
		checksum += u64(markup.value.len)
	}
	b.report('${label}/render', sampling.elapsed[1..])
	println('${label}/render checksum=${checksum}')
}
