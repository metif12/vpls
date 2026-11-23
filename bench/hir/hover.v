module main

import modules.analysis { Project, Source }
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
	mut store := &Store{}
	id := store.open('untitled:hover-bench', 1, text)!
	view := store.view(id)!

	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	declaration := text.last_index('read_') or { panic('missing declaration') }
	local := text.last_index('value') or { panic('missing local') }
	b.hover_query(snapshot, id, declaration, 'hover/${size}/declaration')
	b.hover_query(snapshot, id, local, 'hover/${size}/local')
	mut sampling := Sampling{ batch: b.scaled(1000) }
	mut checksum := u64(0)
	for sampling.next() {
		mut next := analysis.Files.new(store)
		updated := next.source(view)!
		modules := [Module[Source]{'app', [updated]}]
		built := Project.new(view.revision, modules, none)!
		checksum += built.revision
	}
	sampling.report('hover/${size}/build')
	println('hover/${size}/build checksum=${checksum}')
}

fn (b Benchmark) hover_query(snapshot &Project, file FileId,
	offset int, label string) {
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		hover := snapshot.hover(file, offset) or { panic('missing hover') }
		checksum += u64(hover.range.start)
	}
	sampling.report('${label}/lookup')
	println('${label}/lookup checksum=${checksum}')
	sampling = Sampling{ batch: b }
	for sampling.next() {
		hover := snapshot.hover(file, offset) or { panic('missing hover') }
		markup := MarkupContent.new(.markdown, hover.signature(),
			hover.documentation())
		checksum += u64(markup.value.len)
	}
	sampling.report('${label}/render')
	println('${label}/render checksum=${checksum}')
}
