module main

import modules.analysis
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { FileId, Store }

fn test_enum_and_reflection_edits_rebind_without_changing_old_snapshots() {
	mut store := &Store{}
	content := 'const first = 9\nenum Code { first = 1\nsecond = first }\n' +
		'fn f[T](field int) { $for field in T.fields { use(field) } }'
	id := store.open('untitled:language-regions', 1, content)!
	mut registry := analysis.Files.new(store)
	mut view := store.view(id)!
	inputs := [Module[FileId]{'app', [id]}]
	old := registry.snapshot(inputs, none)!
	member_point := content.index('first }')?
	field_point := content.index('field)')?
	member := old.definition(id, member_point)?
	field := old.definition(id, field_point)?
	assert member.target.selection.start == content.index('first = 9')?
	assert field.target.selection.start == content.index('field in T')?
	renamed := content.replace('first = 9', 'renamed = 9')
	changed := '// 中😀\n' + renamed.replace('field in T', 'other in T')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	view = store.view(id)!
	current := registry.snapshot(inputs, none)!
	assert current.definition(id, changed.index('first }')?) == none
	link := current.definition(id, changed.index('field)')?)?
	assert link.target.selection.start == changed.index('field int')?
	assert old.definition(id, member_point)? == member
	assert old.definition(id, field_point)? == field
	store.close(view.uri)!
	assert old.definition(id, field_point)? == field
}

fn test_sql_host_and_field_edits_preserve_protocol_ranges() {
	mut store := &Store{}
	content := 'struct Row {}\nfn f(db int, value int) {\n' +
		'sql db { insert value into Row } }'
	id := store.open('untitled:sql-regions', 1, content)!
	mut registry := analysis.Files.new(store)
	mut view := store.view(id)!
	inputs := [Module[FileId]{'app', [id]}]
	old := registry.snapshot(inputs, none)!
	point := content.index('value into')?
	link := old.definition(id, point)?
	projection := content.replace('insert value into', 'select value from')
	changed := '// 中😀\n' + projection
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	view = store.view(id)!
	after := registry.source(view)!
	current := registry.snapshot(inputs, none)!
	assert current.definition(id, changed.index('value from')?) == none
	table := current.definition(id, changed.index('Row }')?)?
	assert table.target.selection.start == changed.index('Row {}')?
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := after.range(table.source, encoding)!
		offset := after.view.text.offset(range.start, encoding)!
		assert offset == table.source.start
	}
	assert old.definition(id, point)? == link
}

fn test_enum_and_sql_module_names_follow_dependency_visibility_changes() {
	mut store := &Store{}
	library := 'pub const base = 2\npub struct Row {}'
	lib := store.set_disk('file:///language-lib.v', library)!
	content := 'import lib as api\nenum Code { one = api.base }\n' +
		'fn f(db int) { sql db { select from api.Row } }'
	app := store.open('untitled:language-client', 1, content)!
	mut files := analysis.Files.new(store)
	app_view := store.view(app)!
	lib_view := store.view(lib)!
	client := files.source(app_view)!
	inputs := [
		Module[FileId]{'app', [app]},
		Module[FileId]{'lib', [lib]},
	]
	before := files.snapshot(inputs, none)!
	value_point := content.index('base')?
	type_point := content.index('Row')?
	value := before.definition(app, value_point)?
	table := before.definition(app, type_point)?
	assert value.target.symbol.owner.file == lib
	assert table.target.symbol.owner.file == lib
	store.set_disk(lib_view.uri, library.replace('pub ', ''))!
	after := files.snapshot(inputs, none)!
	assert after.definition(app, value_point) == none
	assert after.definition(app, type_point) == none
	assert before.definition(app, value_point)? == value
	assert before.definition(app, type_point)? == table
}
