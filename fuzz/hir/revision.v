module main

import modules.testkit.semantic
import modules.hir { DefinitionLink }
import modules.analysis { Files, Project, Projects, Source }
import modules.project { Module, SourceSelection }
import modules.text { Edit }
import modules.vfs { FileId, Store }
import rand

fn Campaign.compare_links(warm ?DefinitionLink, cold ?DefinitionLink) {
	assert (warm == none) == (cold == none)
	left := warm or { return }
	right := cold or { panic('missing cold definition') }
	assert left.source == right.source
	assert left.target.range == right.target.range
	assert left.target.selection == right.target.selection
	assert semantic.same_binding(left.target.symbol, right.target.symbol)
}

fn Campaign.project_revisions() ! {
	mut store := &Store{}
	uri := 'untitled:revision'
	content := 'struct Item {}\nfn read(value Item) Item { return value }'
	id := store.open(uri, 1, content)!
	files := Files.new(store)
	mut projects := Projects.new(files)
	module_input := Module[FileId]{'app', [id]}
	projects.install(SourceSelection{}.membership([[module_input]]))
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
		mut fresh := Files.new(store)
		cold := fresh.snapshot([module_input], none)!
		budgets := [uint(0), 4096, 64 * 1024]!
		files.budget(budgets[rand.intn(budgets.len)!])
		queried := projects.project(current)!
		point := content_now.last_index('value') or { panic('missing query') }
		expected_link := cold.definition(id, point)
		assert expected_link != none
		link := revised.definition(id, point)
		Campaign.compare_links(link, expected_link)
		actual := queried.definition(id, point)
		Campaign.compare_links(actual, expected_link)
		projects.trim()
		retained := queried.definition(id, point)
		assert retained == actual
		assert link == rebuilt.definition(id, point)
		expected_type := cold.type_definition(id, point)
		inferred := revised.type_definition(id, point)
		Campaign.compare_links(inferred, expected_type)
		expected_refs := cold.references(id, point)
		assert revised.references(id, point) == expected_refs
		hover := revised.hover(id, point) or { panic('missing hover') }
		expected := cold.hover(id, point) or { panic('missing cold hover') }
		assert hover.signature == expected.signature
		previous = revised
	}
}

fn Campaign.dependency_revisions() ! {
	mut store := &Store{}
	client_text := 'import lib\nfn read(row lib.Row) { row.value }'
	app := store.open('untitled:app', 1, client_text)!
	lib := store.open('untitled:lib', 1, 'pub struct Row {}')!
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	mut files := Files.new(store)
	mut previous := files.snapshot(inputs, none)!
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
		updated := files.source(view)!
		revised := previous.refresh(view.revision, [updated])!
		mut fresh := Files.new(store)
		cold := fresh.snapshot(inputs, none)!
		link := revised.definition(app, point)
		Campaign.compare_links(link, cold.definition(app, point))
		expected := cold.type_definition(app, point)
		inferred := revised.type_definition(app, point)
		Campaign.compare_links(inferred, expected)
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
	mut files := Files.new(store)
	initial := [Module[FileId]{'app', [app]}]
	mut previous := files.snapshot(initial, none)!
	point := content.index('extra') or { return error('missing member') }
	assert previous.definition(app, point) == none
	for _ in 0 .. 6 {
		present := rand.intn(2)! == 0
		ids := if present { [app, method] } else { [app] }
		inputs := [Module[FileId]{'app', ids}]
		revised := files.snapshot(inputs, previous)!
		mut fresh := Files.new(store)
		cold := fresh.snapshot(inputs, none)!
		actual := revised.definition(app, point)
		expected := cold.definition(app, point)
		assert (expected != none) == present
		Campaign.compare_links(actual, expected)
		previous = revised
		found := actual or { continue }
		assert found.target.symbol.owner.file == method
	}
}
