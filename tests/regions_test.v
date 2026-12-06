module main

import modules.testkit.semantic { ProjectEditor }
import modules.text { Encoding }

fn test_initializer_dependency_edits_preserve_old_project_origins() {
	library := 'pub struct Item {}\npub fn make() {}'
	content := '// 中😀\nimport lib as api\n' +
		'const cb = fn (p api.Item) api.Item { return p }\n' +
		'struct Box[T] { value T = make[T]() }'
	mut editor, before := ProjectEditor.open(content, library)!
	app := editor.app
	lib := editor.library()!
	client := before.source(app)?
	point := content.index('Item)')?
	link := before.definition(app, point)?
	assert link.target.symbol.owner.file == lib
	generic_point := content.index('T]()')?
	generic := before.definition(app, generic_point)?
	assert generic.target.selection.start == content.index('[T]')? + 1
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := client.range(link.source, encoding)!
		assert client.view.text.offset(range.start, encoding)! == point
	}
	after := editor.replace(lib, library.replace('pub ', ''))!
	assert after.definition(app, point) == none
	assert after.definition(app, generic_point)? == generic
	assert before.definition(app, point)? == link
	editor.close()!
	assert before.definition(app, point)? == link
}

fn test_array_field_role_edits_rebind_without_modifying_old_snapshots() {
	content := 'fn f(index int) { xs := []int{len: index} }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	point := content.last_index('index')?
	link := old.definition(id, point)?
	assert link.target.selection.start == content.index('index int')?
	changed := '// 中😀\n' + content.replace('len:', 'init:')
	current := editor.replace(id, changed)!
	assert current.definition(id, changed.last_index('index')?) == none
	assert old.definition(id, point)? == link
	restored := changed.replace('init:', 'len:')
	fresh := editor.replace(id, restored)!
	updated := fresh.definition(id, restored.last_index('index')?)?
	assert updated.target.symbol.owner == link.target.symbol.owner
	assert updated.target.selection.start == restored.index('index int')?
}
