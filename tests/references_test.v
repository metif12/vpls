module main

import modules.analysis { Project, Source }
import modules.project { Module }
import modules.testkit.tokens
import modules.hir { Span }
import modules.vfs { Store }

fn test_reference_snapshots_rebind_dependencies_without_changing_old_results() {
	mut store := &Store{}
	library := 'pub struct Item { pub:\nvalue int }'
	content := 'import lib as api\nfn f(x api.Item) { x.value }'
	lib := store.set_disk('file:///reference-lib.v', library)!
	app := store.open('untitled:reference-app', 1, content)!
	mut lr := analysis.Files.new(store)
	mut ar := analysis.Files.new(store)
	dependency := store.view(lib)!
	view := store.view(app)!
	first := lr.source(dependency)!
	client := ar.source(view)!
	inputs := [
		Module[Source]{'lib', [first]},
		Module[Source]{'app', [client]},
	]
	before := Project.new(view.revision, inputs, none)!
	point := content.index('value')?
	link := before.definition(app, point)?
	references := before.references(app, point)
	assert references.items.len == 2
	assert references.items[0].file == lib
	assert references.items[1].file == app
	assert references.in_file(app).items.len == 1
	changed := '// 中😀\n' + library.replace('pub:', 'mut:')
	store.set_disk(dependency.uri, changed)!
	current_view := store.view(lib)!
	updated := lr.source(current_view)!
	reused := ar.source(store.view(app)!)!
	modules := [
		Module[Source]{'app', [reused]},
		Module[Source]{'lib', [updated]},
	]
	after := Project.new(reused.view.revision, modules, none)!
	assert after.references(app, point).items.len == 0
	declaration := changed.index('value')?
	assert after.references(lib, declaration).items.len == 1
	current := after.definition(lib, declaration)?
	assert current.target.symbol != link.target.symbol
	assert current.target.selection.start == declaration
	assert before.definition(app, point)? == link
	assert references.items.len == 2
	assert references.items[0].range.start == library.index('value')?
	store.close(view.uri)!
	assert references.items[1].range.start == point
}

fn test_reference_index_is_independent_of_file_and_module_input_order() {
	mut store := &Store{}
	library := 'pub fn make() {}'
	lib := store.set_disk('file:///ref-library.v', library)!
	first := 'import lib as api\nfn f() { api.make() }'
	second := 'import lib { make }\nfn g() { make() }'
	app := store.open('untitled:ref-first', 1, first)!
	other := store.open('untitled:ref-second', 1, second)!
	mut sources := []Source{}
	for file in [lib, app, other] {
		view := store.view(file)!
		mut registry := analysis.Files.new(store)
		sources << registry.source(view)!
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
	before := Project.new(revision, inputs, none)!
	after := Project.new(revision, reversed, none)!
	point := first.index('make')?
	left := before.references(app, point)
	right := after.references(app, point)
	assert left.items.len == 4
	assert right.items.len == left.items.len
	for slot in 0 .. left.items.len {
		assert left.items[slot] == right.items[slot]
	}
	assert left.in_file(lib).items[0].kind == .declaration
	other_uses := left.in_file(other).items
	expected := [second.index('make')?, second.last_index('make')?]
	assert other_uses.map(it.range.start) == expected
	imported := other_uses[0].range
	for area in [imported, Span{0, second.len}] {
		hits := tokens.highlights(before, other, area)!
		selected := hits.filter(it.range == imported)
		assert selected.len == 1
		assert selected[0].kind == .function
		assert !selected[0].modifiers.has(.declaration)
	}
}

fn test_embedded_type_and_field_share_a_token_without_sharing_identity() {
	mut store := &Store{}
	content := 'import lib\nstruct Box { lib.Base }\n' +
		'fn f(x Box) { x.Base }'
	point := content.index('Base')?
	library := ' '.repeat(point - 11) + 'pub struct Base {}'
	lib := store.set_disk('file:///same-offset.v', library)!
	app := store.open('untitled:embed', 1, content)!
	mut sources := []Source{}
	for file in [lib, app] {
		view := store.view(file)!
		mut registry := analysis.Files.new(store)
		sources << registry.source(view)!
	}
	inputs := [
		Module[Source]{'lib', [sources[0]]},
		Module[Source]{'app', [sources[1]]},
	]
	snapshot := Project.new(store.view(app)!.revision, inputs, none)!
	typ := snapshot.definition(app, point)?
	field := snapshot.definition(app, content.last_index('Base')?)?
	assert typ.target.selection == field.target.selection
	assert typ.target.symbol != field.target.symbol
	assert typ.target.symbol.owner.file == lib
	assert field.target.symbol.owner.file == app
	type_uses := snapshot.references(app, point)
	assert type_uses.items.filter(it.kind == .reference).len == 1
	field_uses := snapshot.references(app, field.source.start)
	assert field_uses.items.filter(it.kind == .reference).len == 1
}
