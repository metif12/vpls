module main

import modules.analysis { Project, Source }
import modules.project { Module }
import modules.vfs { FileId, Store }

fn (b Benchmark) run_references() ! {
	for size in [10, 1000] {
		b.reference_size(size)!
	}
}

fn (b Benchmark) reference_size(size int) ! {
	mut store := &Store{}
	lib := store.set_disk('file:///reference-lib.v',
		'pub struct Item { pub:\nvalue int }')!
	content := 'import lib as api\nfn f(x api.Item) {\n' +
		'x.value\n'.repeat(size) + '}'
	app := store.open('untitled:references', 1, content)!
	mut lr := analysis.Files.new(store)
	mut ar := analysis.Files.new(store)
	view := store.view(app)!
	dependency := store.view(lib)!

	library := lr.source(dependency)!
	client := ar.source(view)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [library]},
	]
	snapshot := Project.new(view.revision, inputs, none)!
	offset := content.last_index('value') or { panic('missing reference') }
	references := snapshot.references(app, offset)
	if references.items.len != size + 1 {
		panic('references: benchmark expectation failed')
	}
	if references.in_file(app).items.len != size {
		panic('references: benchmark expectation failed')
	}
	b.reference_query(snapshot, app, offset, 'references/${size}')
	construction := b.scaled(1000)
	construction.build_body_names(store, view, library, 'references/${size}')!
}

fn (b Benchmark) reference_query(snapshot &Project, file FileId,
	offset int, label string) {
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		references := snapshot.references(file, offset)
		checksum += u64(references.items.len)
		checksum += u64(references.items[references.items.len - 1].range.start)
	}
	sampling.report('${label}/lookup')
	println('${label}/lookup checksum=${checksum}')
	sampling = Sampling{ batch: b }
	for sampling.next() {
		local := snapshot.references(file, offset).in_file(file)
		checksum += u64(local.items.len)
	}
	sampling.report('${label}/file')
	println('${label}/file checksum=${checksum}')
	sampling = Sampling{ batch: b }
	for sampling.next() {
		references := snapshot.references(file, offset)
		for item in references.items {
			used := u64(item.kind != .declaration)
			checksum += used * u64(item.range.start)
		}
	}
	sampling.report('${label}/enumerate')
	println('${label}/enumerate checksum=${checksum}')
}
