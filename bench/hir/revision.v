module main

import modules.testkit.semantic
import modules.analysis { Files, Project, Projects, Source }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { FileId, Store }

const revision_prefixes = ['\n', '']!
const revision_types = ['string', 'int']!

fn (b Benchmark) run_project_revisions() ! {
	b.unrelated_signature_edits(false)!
	b.unrelated_signature_edits(true)!
	for size in [10, 1000] {
		b.project_revisions(size)!
		b.session_revisions(size)!
	}
}

fn (b Benchmark) project_revisions(size int) ! {
	mut store := &Store{}
	mut modules := []Module[Source]{cap: size}
	mut ids := []FileId{cap: size}
	mut files := Files.new(store)
	for slot in 0 .. size {
		uri := 'untitled:revision-${slot}'
		content := 'fn read(value int) int { return value }'
		id := store.open(uri, 1, content)!
		ids << id
	}
	for slot in 0 .. size {
		view := store.view(ids[slot])!
		source := files.source(view)!
		modules << Module[Source]{'mod${slot}', [source]}
	}
	before := store.view(ids[0])!
	snapshot := Project.new(before.revision, modules, none)!
	point := before.text.content.last_index('value') or { panic('query') }
	snapshot.definition(before.id, point) or { panic('missing definition') }
	mut sampling := Sampling{ batch: b.scaled(100) }
	mut version := i32(1)
	mut checksum := u64(0)
	for sampling.next() {
		version++
		prefix := revision_prefixes[version % revision_prefixes.len]
		edit := Edit{ text: prefix + before.text.content }
		store.change(before.uri, version, [edit], .utf16)!
		after := store.view(before.id)!
		source := files.source(after)!
		updated := snapshot.refresh(after.revision, [source])!
		offset := point + prefix.len
		hover := updated.hover(before.id, offset) or { panic('hover') }
		checksum += u64(hover.range.start)
	}
	label := 'project/${size}/changed-input-hover'
	sampling.report(label)
	println('${label} checksum=${checksum}')
}

fn (b Benchmark) unrelated_signature_edits(global bool) ! {
	mut store := &Store{}
	body := if global {
		'struct Row {}\nfn read() {\n' + ' Row{}\n'.repeat(1000) + '}'
	} else {
		'fn read(value int) {\n' + ' value\n'.repeat(1000) + '}'
	}
	app := store.open('untitled:consumer', 1, body)!
	uri := 'untitled:unrelated'
	lib := store.open(uri, 1, 'fn changed(value int) {}')!
	mut app_registry := analysis.Files.new(store)
	mut lib_registry := analysis.Files.new(store)
	app_view := store.view(app)!
	lib_view := store.view(lib)!
	client := app_registry.source(app_view)!
	library := lib_registry.source(lib_view)!
	app_module := Module[Source]{'app', [client]}
	lib_module := Module[Source]{'lib', [library]}
	inputs := [app_module, lib_module]
	mut previous := Project.new(lib_view.revision, inputs, none)!
	name := if global { 'Row' } else { 'value' }
	point := body.last_index(name) or { panic('query') }
	expected := previous.definition(app, point) or { panic('definition') }
	mut sampling := Sampling{ batch: b.scaled(100) }
	mut version := i32(1)
	for sampling.next() {
		version++
		typ := revision_types[version % revision_types.len]
		edit := Edit{ text: 'fn changed(value ${typ}) {}' }
		store.change(uri, version, [edit], .utf16)!
		view := store.view(lib)!
		updated := lib_registry.source(view)!
		revised := previous.refresh(view.revision, [updated])!
		actual := revised.definition(app, point) or { panic('definition') }
		if actual != expected {
			panic('revision: benchmark expectation failed')
		}
		previous = revised
	}
	scope := if global { 'module' } else { 'local' }
	label := 'project/unrelated-signature/${scope}-definition'
	sampling.report(label)
}

fn (b Benchmark) run_dependency_validation() ! {
	b.unrelated_signature_edits(false)!
	b.unrelated_signature_edits(true)!
	for size in [10, 1000, 10000] {
		b.dependency_validation(size)!
	}
}

fn (b Benchmark) dependency_validation(size int) ! {
	mut store := &Store{}
	mut ids := []FileId{cap: size}
	mut modules := []Module[FileId]{cap: size}
	for slot in 0 .. size {
		uri := 'untitled:dependency-${slot}'
		id := store.open(uri, 1, 'fn f() {}')!
		ids << id
		modules << Module[FileId]{'mod${slot}', [id]}
	}
	outside := store.open('untitled:outside', 1, '')!
	files := Files.new(store)
	mut projects := Projects.new(files)
	projects.install(semantic.membership(mut store, modules)!)
	original := projects.project(store.view(ids[0])!)!
	projects.trim()
	batch := Benchmark{int_max(20, b.iterations / 100)}
	mut sampling := Sampling{ batch: batch }
	mut version := i32(1)
	for sampling.next() {
		version++
		view := store.view(outside)!
		store.change(view.uri, version, [Edit{ text: '' }], .utf16)!
		current := projects.project(store.view(ids[0])!)!
		if voidptr(current) != voidptr(original) {
			panic('revision: benchmark expectation failed')
		}
		projects.trim()
	}
	sampling.report('validation/${size}/unrelated-edit')
	mut changed := Sampling{ batch: batch }
	for changed.next() {
		version++
		view := store.view(ids[0])!
		prefix := revision_prefixes[version % revision_prefixes.len]
		edit := Edit{ text: prefix + 'fn f() {}' }
		store.change(view.uri, version, [edit], .utf16)!
		current := projects.project(store.view(ids[0])!)!
		source := current.source(ids[0]) or { panic('missing source') }
		if source.view.text.content != edit.text {
			panic('revision: benchmark expectation failed')
		}
		projects.trim()
	}
	changed.report('validation/${size}/one-edit')
}
