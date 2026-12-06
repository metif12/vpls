module main

import modules.analysis { Project }
import modules.vfs { FileId }

fn (b Benchmark) reference_size(size int) ! {
	content := 'import lib as api\nfn f(x api.Item) {\n' +
		'x.value\n'.repeat(size) + '}'
	library := 'pub struct Item { pub:\nvalue int }'
	workspace := BodyWorkspace.new(content, library)!
	offset := content.last_index('value') or { panic('missing reference') }
	app := workspace.view.id
	snapshot := workspace.project
	references := snapshot.references(app, offset)
	if references.items.len != size + 1 {
		panic('references: benchmark expectation failed')
	}
	if references.in_file(app).items.len != size {
		panic('references: benchmark expectation failed')
	}
	b.reference_query(snapshot, app, offset, 'references/${size}')
	construction := b.scaled(1000)
	workspace.build(construction, 'references/${size}')!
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
