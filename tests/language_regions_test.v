module main

import modules.testkit.semantic { ProjectEditor }
import modules.text { Encoding }

fn test_enum_and_reflection_edits_rebind_without_changing_old_snapshots() {
	content := 'const first = 9\nenum Code { first = 1\nsecond = first }\n' +
		'fn f[T](field int) { $for field in T.fields { use(field) } }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	member_point := content.index('first }')?
	field_point := content.index('field)')?
	member := old.definition(id, member_point)?
	field := old.definition(id, field_point)?
	assert member.target.selection.start == content.index('first = 9')?
	assert field.target.selection.start == content.index('field in T')?
	renamed := content.replace('first = 9', 'renamed = 9')
	changed := '// 中😀\n' + renamed.replace('field in T', 'other in T')
	current := editor.replace(id, changed)!
	assert current.definition(id, changed.index('first }')?) == none
	link := current.definition(id, changed.index('field)')?)?
	assert link.target.selection.start == changed.index('field int')?
	assert old.definition(id, member_point)? == member
	assert old.definition(id, field_point)? == field
	editor.close()!
	assert old.definition(id, field_point)? == field
}

fn test_sql_host_and_field_edits_preserve_protocol_ranges() {
	content := 'struct Row {}\nfn f(db int, value int) {\n' +
		'sql db { insert value into Row } }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	point := content.index('value into')?
	link := old.definition(id, point)?
	projection := content.replace('insert value into', 'select value from')
	changed := '// 中😀\n' + projection
	current := editor.replace(id, changed)!
	after := current.source(id)?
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
	library := 'pub const base = 2\npub struct Row {}'
	content := 'import lib as api\nenum Code { one = api.base }\n' +
		'fn f(db int) { sql db { select from api.Row } }'
	mut editor, before := ProjectEditor.open(content, library)!
	app := editor.app
	lib := editor.library()!
	value_point := content.index('base')?
	type_point := content.index('Row')?
	value := before.definition(app, value_point)?
	table := before.definition(app, type_point)?
	assert value.target.symbol.owner.file == lib
	assert table.target.symbol.owner.file == lib
	after := editor.replace(lib, library.replace('pub ', ''))!
	assert after.definition(app, value_point) == none
	assert after.definition(app, type_point) == none
	assert before.definition(app, value_point)? == value
	assert before.definition(app, type_point)? == table
}
