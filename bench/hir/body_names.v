module main

import modules.analysis { Project, Source }
import modules.project { Module }
import modules.vfs { FileId, Store, View }

struct BodyWorkspace {
	store   &Store
	view    View
	library Source
	project &Project
}

fn BodyWorkspace.new(content string, dependency string) !BodyWorkspace {
	mut store := &Store{}
	lib := store.set_disk('file:///lib.v', dependency)!
	app := store.open('untitled:app', 1, content)!
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	mut files := analysis.Files.new(store)
	snapshot := files.snapshot(inputs, none)!
	library := snapshot.source(lib) or { return error('missing library') }
	return BodyWorkspace{store, store.view(app)!, library, snapshot}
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
	library := 'pub fn make() {}\npub struct Item {}'
	workspace := BodyWorkspace.new(content, library)!
	points := {
		'value': content.last_index('make') or { panic('make') }
		'type':  content.last_index('Item') or { panic('Item') }
	}
	for kind, offset in points {
		workspace.measure(b, offset, '${label}/${kind}')
	}
	construction := b.scaled(1000)
	workspace.build(construction, label)!
}

fn (w BodyWorkspace) measure(batch Benchmark, offset int, label string) {
	mut sampling := Sampling{ batch: batch }
	mut checksum := 0
	for sampling.next() {
		link := w.project.definition(w.view.id, offset) or { panic(label) }
		checksum += link.target.selection.start
	}
	sampling.report('body-name/${label}')
	println('body-name/${label} checksum=${checksum}')
}

fn (w BodyWorkspace) build(benchmark Benchmark, label string) ! {
	library := w.library
	mut sampling := Sampling{ batch: benchmark }
	mut checksum := u64(0)
	for sampling.next() {
		mut registry := analysis.Files.new(w.store)
		client := registry.source(w.view)!
		app := Module[Source]{'app', [client]}
		lib := Module[analysis.Source]{'lib', [library]}
		snapshot := Project.new(w.view.revision, [app, lib], none)!
		checksum += snapshot.revision
	}
	sampling.report('body-name-build/${label}')
	println('body-name-build/${label} checksum=${checksum}')
}
