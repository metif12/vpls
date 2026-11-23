module main

import modules.testkit.semantic
import modules.analysis { Files, Project, Projects, Source }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { FileId, Store }
import rand

fn Campaign.project_revisions() ! {
	mut store := &Store{}
	uri := 'untitled:revision'
	content := 'struct Item {}\nfn read(value Item) Item { return value }'
	id := store.open(uri, 1, content)!
	files := Files.new(store)
	mut projects := Projects.new(files)
	module_input := Module[FileId]{'app', [id]}
	projects.install(semantic.membership(mut store, [module_input])!)
	mut registry := analysis.Files.new(store)
	view := store.view(id)!

	source := registry.source(view)!
	mut inputs := [Module[analysis.Source]{'app', [source]}]
	mut previous := Project.new(view.revision, inputs, none)!
	forms := [
		content,
		content.replace('return value', 'copy := value\nreturn copy'),
		content.replace('Item', 'Other'),
		'import absent\n' + content,
		content.replace('value Item', 'value &Item'),
		content.replace('return value', 'return /* 中😀 */ value'),
		content.replace('value }', 'value/* tail */ }'),
		content.replace('return value', 'return\nvalue'),
	]
	for version in 2 .. 6 {
		form := forms[rand.intn(forms.len)!]
		content_now := '// revision\n'.repeat(rand.intn(4)!) + form
		store.change(uri, version, [Edit{ text: content_now }], .utf16)!
		current := store.view(id)!
		updated := registry.source(current)!
		inputs = [Module[analysis.Source]{'app', [updated]}]
		revised := previous.refresh(current.revision, [updated])!
		rebuilt := Project.new(current.revision, inputs, previous)!
		cold_source := registry.source(current)!
		cold_inputs := [Module[analysis.Source]{'app', [cold_source]}]
		cold := Project.new(current.revision, cold_inputs, none)!
		budgets := [uint(0), 4096, 64 * 1024]!
		files.budget(budgets[rand.intn(budgets.len)!])
		queried := projects.project(current)!
		point := content_now.last_index('value') or { panic('missing query') }
		assert revised.definition(id, point) == cold.definition(id, point)
		actual := queried.definition(id, point) or {
			panic('missing query result')
		}
		expected_link := cold.definition(id, point) or {
			panic('missing oracle')
		}
		assert actual.target.selection == expected_link.target.selection
		projects.trim()
		retained := queried.definition(id, point) or { panic('lost result') }
		assert retained == actual
		assert revised.definition(id, point) == rebuilt.definition(id, point)
		expected_type := cold.type_definition(id, point)
		assert revised.type_definition(id, point) == expected_type
		expected_refs := cold.references(id, point)
		assert revised.references(id, point) == expected_refs
		hover := revised.hover(id, point) or { panic('missing hover') }
		expected := cold.hover(id, point) or { panic('missing cold hover') }
		assert hover.signature() == expected.signature()
		previous = revised
	}
}

fn Campaign.dependency_revisions() ! {
	mut store := &Store{}
	client_text := 'import lib\nfn read(row lib.Row) { row.value }'
	app := store.open('untitled:app', 1, client_text)!
	lib := store.open('untitled:lib', 1, 'pub struct Row {}')!
	mut app_registry := analysis.Files.new(store)
	mut lib_registry := analysis.Files.new(store)
	app_view := store.view(app)!
	lib_view := store.view(lib)!
	client := app_registry.source(app_view)!
	library := lib_registry.source(lib_view)!
	client_module := Module[analysis.Source]{'app', [client]}
	library_module := Module[analysis.Source]{'lib', [library]}
	mut inputs := [client_module, library_module]
	mut previous := Project.new(lib_view.revision, inputs, none)!
	point := client_text.index('value') or { panic('missing query') }
	assert previous.definition(app, point) == none
	forms := [
		'pub struct Row { pub: value int }',
		'pub struct Row { value int }',
		'pub struct Row { pub: value Other }\npub struct Other {}',
		'pub struct Row { pub: other int }',
		'pub struct Base { pub: value int }\npub type Row = Base',
	]
	for version in 2 .. 7 {
		old_result := previous.definition(app, point)
		form := forms[rand.intn(forms.len)!]
		content := '// shifted\n'.repeat(rand.intn(4)!) + form
		store.change('untitled:lib', version, [Edit{ text: content }], .utf16)!
		view := store.view(lib)!
		updated := lib_registry.source(view)!
		revised := previous.refresh(view.revision, [updated])!
		current := revised.source(app) or { panic('missing source') }
		inputs[0] = Module[analysis.Source]{'app', [current]}
		inputs[1] = Module[analysis.Source]{'lib', [updated]}
		app_now := store.view(app)!
		cold_app := app_registry.source(app_now)!
		cold_lib := lib_registry.source(view)!
		cold_inputs := [
			Module[analysis.Source]{'app', [cold_app]},
			Module[analysis.Source]{'lib', [cold_lib]},
		]
		cold := Project.new(view.revision, cold_inputs, none)!
		assert revised.definition(app, point) == cold.definition(app, point)
		expected := cold.type_definition(app, point)
		assert revised.type_definition(app, point) == expected
		assert previous.definition(app, point) == old_result
		previous = revised
	}
}

fn Campaign.member_memberships() ! {
	mut store := &Store{}
	content := 'struct Row {}\nfn f(row Row) { row.extra() }'
	app := store.open('untitled:member-app', 1, content)!
	method := store.open('untitled:method-file', 1,
		'fn (row Row) extra() {}')!
	view := store.view(app)!
	target := store.view(method)!
	mut ids := analysis.Files.new(store)
	client := ids.source(view)!
	ids = analysis.Files.new(store)
	extension := ids.source(target)!
	initial := [Module[analysis.Source]{'app', [client]}]
	mut previous := Project.new(view.revision, initial, none)!
	point := content.index('extra') or { return error('missing member') }
	assert previous.definition(app, point) == none
	for _ in 0 .. 6 {
		present := rand.intn(2)! == 0
		mut sources := [client]
		if present {
			sources << extension
		}
		inputs := [Module[analysis.Source]{'app', sources}]
		revised := Project.new(view.revision, inputs, previous)!
		mut fresh_ids := analysis.Files.new(store)
		cold_app := fresh_ids.source(view)!
		fresh_ids = analysis.Files.new(store)
		cold_method := fresh_ids.source(target)!
		mut cold_sources := [cold_app]
		if present {
			cold_sources << cold_method
		}
		cold_inputs := [Module[analysis.Source]{'app', cold_sources}]
		cold := Project.new(view.revision, cold_inputs, none)!
		actual := revised.definition(app, point)
		expected := cold.definition(app, point)
		assert (expected != none) == present
		assert (actual != none) == present
		previous = revised
		found := actual or { continue }
		oracle := expected or { return error('missing cold definition') }
		left, right := found.target, oracle.target
		assert found.source == oracle.source
		assert left.range == right.range
		assert left.selection == right.selection
		assert semantic.same_binding(left.symbol, right.symbol)
		assert left.symbol.owner.file == method
	}
}
