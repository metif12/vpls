module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { Store }

fn test_reference_snapshots_rebind_dependencies_without_changing_old_results() {
	mut store := Store.new()
	library := 'pub struct Item { pub:\nvalue int }'
	content := 'import lib as api\nfn f(x api.Item) { x.value }'
	lib := store.set_disk('file:///reference-lib.v', library)!
	app := store.open('untitled:reference-app', 1, content)!
	mut lr := Registry.new(lib)
	mut ar := Registry.new(app)
	dependency := store.view(lib)!
	view := store.view(app)!
	first := File.new(dependency.text)!.source(dependency, mut lr)!
	client := File.new(view.text)!.source(view, mut ar)!
	inputs := [
		Module[Source]{'lib', [first]},
		Module[Source]{'app', [client]},
	]
	before := Project.new(view.revision, inputs)!
	point := content.index('value')?
	link := before.definition(app, point)?
	references := before.references(app, point, true)
	assert references.len() == 2
	assert references.get(0).file == lib
	assert references.get(1).file == app
	assert references.in_file(app).len() == 1
	changed := '// 中😀\n' + library.replace('pub:', 'mut:')
	store.set_disk(dependency.uri, changed)!
	current_view := store.view(lib)!
	updated := File.new(current_view.text)!.source(current_view, mut lr)!
	reused := client.reuse(store.view(app)!)?
	modules := [
		Module[Source]{'app', [reused]},
		Module[Source]{'lib', [updated]},
	]
	after := Project.new(reused.view.revision, modules)!
	assert after.references(app, point, true).len() == 0
	declaration := changed.index('value')?
	assert after.references(lib, declaration, true).len() == 1
	current := after.definition(lib, declaration)?
	assert current.target.symbol == link.target.symbol
	assert before.definition(app, point)? == link
	assert references.len() == 2
	assert references.get(0).range.start == library.index('value')?
	store.close(view.uri)!
	assert references.get(1).range.start == point
}

fn test_reference_index_is_independent_of_file_and_module_input_order() {
	mut store := Store.new()
	library := 'pub fn make() {}'
	lib := store.set_disk('file:///ref-library.v', library)!
	first := 'import lib as api\nfn f() { api.make() }'
	second := 'import lib { make }\nfn g() { make() }'
	app := store.open('untitled:ref-first', 1, first)!
	other := store.open('untitled:ref-second', 1, second)!
	mut sources := []Source{}
	for file in [lib, app, other] {
		view := store.view(file)!
		mut registry := Registry.new(file)
		sources << File.new(view.text)!.source(view, mut registry)!
	}
	inputs := [
		Module[Source]{'app', [sources[1], sources[2]]},
		Module[Source]{'lib', [sources[0]]},
	]
	reversed := [
		Module[Source]{'lib', [sources[0]]},
		Module[Source]{'app', [sources[2], sources[1]]},
	]
	revision := store.view(app)!.revision
	before := Project.new(revision, inputs)!
	after := Project.new(revision, reversed)!
	point := first.index('make')?
	left := before.references(app, point, true)
	right := after.references(app, point, true)
	assert left.len() == 3
	assert right.len() == left.len()
	for slot in 0 .. left.len() {
		assert left.get(slot) == right.get(slot)
	}
	assert left.in_file(lib).get(0).kind == .declaration
	assert left.in_file(other).get(0).range.start == second.last_index('make')?
}

fn test_embedded_type_and_field_share_a_token_without_sharing_identity() {
	mut store := Store.new()
	content := 'import lib\nstruct Box { lib.Base }\n' +
		'fn f(x Box) { x.Base }'
	point := content.index('Base')?
	library := ' '.repeat(point - 11) + 'pub struct Base {}'
	lib := store.set_disk('file:///same-offset.v', library)!
	app := store.open('untitled:embed', 1, content)!
	mut sources := []Source{}
	for file in [lib, app] {
		view := store.view(file)!
		mut registry := Registry.new(file)
		sources << File.new(view.text)!.source(view, mut registry)!
	}
	inputs := [
		Module[Source]{'lib', [sources[0]]},
		Module[Source]{'app', [sources[1]]},
	]
	snapshot := Project.new(store.view(app)!.revision, inputs)!
	typ := snapshot.definition(app, point)?
	field := snapshot.definition(app, content.last_index('Base')?)?
	assert typ.target.selection == field.target.selection
	assert typ.target.symbol != field.target.symbol
	assert typ.target.symbol.owner.file == lib
	assert field.target.symbol.owner.file == app
	assert snapshot.references(app, point, false).len() == 1
	assert snapshot.references(app, field.source.start, false).len() == 1
}
