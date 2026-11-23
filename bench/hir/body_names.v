module main

import modules.analysis { Project, Source }
import modules.project { Module }
import modules.vfs { FileId, Store, View }

fn (b Benchmark) run_body_names() ! {
	for count in [10, 1000] {
		b.body_name_size(count)!
	}
}

fn (b Benchmark) body_name_size(count int) ! {
	header := 'import lib as api\nfn f[T](seed int) {'
	names := header + '{ api.make()\nseed as api.Item }'.repeat(count) + '}'
	b.body_name_case(names, 'names/${count}')!
	captures := header + 'call(fn [seed] (p T) {'.repeat(count) +
		'api.make()\nseed as api.Item' + '})'.repeat(count) + '}'
	b.body_name_case(captures, 'captures/${count}')!
}

fn (b Benchmark) body_name_case(content string, label string) ! {
	mut store := &Store{}
	lib := store.set_disk('file:///lib.v',
		'pub fn make() {}\npub struct Item {}')!
	app := store.open('untitled:body-names', 1, content)!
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
	points := {
		'value': content.last_index('make') or { panic('make') }
		'type':  content.last_index('Item') or { panic('Item') }
	}
	for kind, offset in points {
		b.measure_body_name(snapshot, app, offset, '${label}/${kind}')
	}
	construction := b.scaled(1000)
	construction.build_body_names(store, view, library, label)!
}

fn (b Benchmark) measure_body_name(snapshot &Project, file FileId,
	offset int, label string) {
	mut sampling := Sampling{ batch: b }
	mut checksum := 0
	for sampling.next() {
		link := snapshot.definition(file, offset) or { panic('missing name') }
		checksum += link.target.selection.start
	}
	sampling.report('body-name/${label}')
	println('body-name/${label} checksum=${checksum}')
}

fn (b Benchmark) build_body_names(store &Store, view View,
	library Source, label string) ! {
	mut sampling := Sampling{ batch: b }
	mut checksum := u64(0)
	for sampling.next() {
		mut registry := analysis.Files.new(store)
		client := registry.source(view)!
		app := Module[Source]{'app', [client]}
		lib := Module[Source]{'lib', [library]}
		snapshot := Project.new(view.revision, [app, lib], none)!
		checksum += snapshot.revision
	}
	sampling.report('body-name-build/${label}')
	println('body-name-build/${label} checksum=${checksum}')
}
