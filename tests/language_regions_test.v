module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { Store }

fn test_enum_and_reflection_edits_rebind_without_changing_old_snapshots() {
	mut store := Store.new()
	content := 'const first = 9\nenum Code { first = 1\nsecond = first }\n' +
		'fn f[T](field int) { $for field in T.fields { use(field) } }'
	id := store.open('untitled:language-regions', 1, content)!
	mut registry := Registry.new(id)
	mut view := store.view(id)!
	before := File.new(view.text)!.source(view, mut registry)!
	inputs := [Module[Source]{'app', [before]}]
	old := Project.new(before.view.revision, inputs)!
	member_point := content.index('first }')?
	field_point := content.index('field)')?
	member := old.definition(id, member_point)?
	field := old.definition(id, field_point)?
	assert member.target.selection.start == content.index('first = 9')?
	assert field.target.selection.start == content.index('field in T')?
	renamed := content.replace('first = 9', 'renamed = 9')
	changed := '// 中😀\n' + renamed.replace('field in T', 'other in T')
	store.change(before.view.uri, 2, [Edit{ text: changed }], .utf16)!
	view = store.view(id)!
	after := File.new(view.text)!.source(view, mut registry)!
	modules := [Module[Source]{'app', [after]}]
	current := Project.new(after.view.revision, modules)!
	assert current.definition(id, changed.index('first }')?) == none
	link := current.definition(id, changed.index('field)')?)?
	assert link.target.selection.start == changed.index('field int')?
	assert old.definition(id, member_point)? == member
	assert old.definition(id, field_point)? == field
	store.close(before.view.uri)!
	assert old.definition(id, field_point)? == field
}

fn test_sql_host_and_field_edits_preserve_protocol_ranges() {
	mut store := Store.new()
	content := 'struct Row {}\nfn f(db int, value int) {\n' +
		'sql db { insert value into Row } }'
	id := store.open('untitled:sql-regions', 1, content)!
	mut registry := Registry.new(id)
	mut view := store.view(id)!
	before := File.new(view.text)!.source(view, mut registry)!
	inputs := [Module[Source]{'app', [before]}]
	old := Project.new(view.revision, inputs)!
	point := content.index('value into')?
	link := old.definition(id, point)?
	projection := content.replace('insert value into', 'select value from')
	changed := '// 中😀\n' + projection
	store.change(before.view.uri, 2, [Edit{ text: changed }], .utf16)!
	view = store.view(id)!
	after := File.new(view.text)!.source(view, mut registry)!
	modules := [Module[Source]{'app', [after]}]
	current := Project.new(view.revision, modules)!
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
	mut store := Store.new()
	library := 'pub const base = 2\npub struct Row {}'
	lib := store.set_disk('file:///language-lib.v', library)!
	content := 'import lib as api\nenum Code { one = api.base }\n' +
		'fn f(db int) { sql db { select from api.Row } }'
	app := store.open('untitled:language-client', 1, content)!
	mut ar := Registry.new(app)
	mut lr := Registry.new(lib)
	app_view := store.view(app)!
	lib_view := store.view(lib)!
	client := File.new(app_view.text)!.source(app_view, mut ar)!
	dependency := File.new(lib_view.text)!.source(lib_view, mut lr)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [dependency]},
	]
	before := Project.new(client.view.revision, inputs)!
	value_point := content.index('base')?
	type_point := content.index('Row')?
	value := before.definition(app, value_point)?
	table := before.definition(app, type_point)?
	assert value.target.symbol.owner.file == lib
	assert table.target.symbol.owner.file == lib
	store.set_disk(dependency.view.uri, library.replace('pub ', ''))!
	updated := store.view(lib)!
	hidden := File.new(updated.text)!.source(updated, mut lr)!
	reused := client.reuse(store.view(app)!)?
	modules := [
		Module[Source]{'app', [reused]},
		Module[Source]{'lib', [hidden]},
	]
	after := Project.new(reused.view.revision, modules)!
	assert after.definition(app, value_point) == none
	assert after.definition(app, type_point) == none
	assert before.definition(app, value_point)? == value
	assert before.definition(app, type_point)? == table
}
