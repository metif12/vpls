module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { FileId, Store }

fn (b Benchmark) run_references() ! {
	for size in [10, 1000] {
		b.reference_size(size)!
	}
}

fn (b Benchmark) reference_size(size int) ! {
	mut store := Store.new()
	lib := store.set_disk('file:///reference-lib.v',
		'pub struct Item { pub:\nvalue int }')!
	content := 'import lib as api\nfn f(x api.Item) {\n' +
		'x.value\n'.repeat(size) + '}'
	app := store.open('untitled:references', 1, content)!
	mut lr := Registry.new(lib)
	mut ar := Registry.new(app)
	view := store.view(app)!
	dependency := store.view(lib)!
	file := File.new(view.text)!
	library := File.new(dependency.text)!.source(dependency, mut lr)!
	client := file.source(view, mut ar)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [library]},
	]
	snapshot := Project.new(view.revision, inputs)!
	offset := content.last_index('value') or { panic('missing reference') }
	references := snapshot.references(app, offset, true)
	assert references.len() == size + 1
	assert references.in_file(app).len() == size
	b.reference_query(snapshot, app, offset, 'references/${size}')
	construction := Benchmark{int_max(1, b.iterations / 1000)}
	construction.build_body_names(file, view, library, 'references/${size}')!
}

fn (b Benchmark) reference_query(snapshot &Project, file FileId,
	offset int, label string) {
	mut sampling := Sampling{ iterations: b.iterations }
	mut checksum := u64(0)
	for sampling.next() {
		references := snapshot.references(file, offset, true)
		checksum += u64(references.len())
		checksum += u64(references.get(references.len() - 1).range.start)
	}
	b.report('${label}/lookup', sampling.elapsed[1..])
	println('${label}/lookup checksum=${checksum}')
	sampling = Sampling{ iterations: b.iterations }
	for sampling.next() {
		local := snapshot.references(file, offset, true).in_file(file)
		checksum += u64(local.len())
	}
	b.report('${label}/file', sampling.elapsed[1..])
	println('${label}/file checksum=${checksum}')
	sampling = Sampling{ iterations: b.iterations }
	for sampling.next() {
		references := snapshot.references(file, offset, false)
		for slot in 0 .. references.len() {
			checksum += u64(references.get(slot).range.start)
		}
	}
	b.report('${label}/enumerate', sampling.elapsed[1..])
	println('${label}/enumerate checksum=${checksum}')
}
