module main

import modules.testkit.semantic { ProjectEditor }
import modules.analysis
import modules.project { Module }
import modules.text { Encoding }
import modules.vfs { FileId, Store }

fn test_body_edits_keep_old_project_links_and_update_current_locations() {
	content := 'fn f(x int) { y := x\nuse(y) }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	offset := content.index('use(y)')? + 4
	link := old.definition(id, offset)?
	assert link.target.selection.start == content.index('y :=')?
	changed := '// 中😀\n' + content.replace('y := x', 'y := x + 1')
	current := editor.replace(id, changed)!
	after := current.source(id)?
	point := changed.index('use(y)')? + 4
	updated := current.definition(id, point)?
	assert updated.target.symbol.owner == link.target.symbol.owner
	assert updated.target.selection != link.target.selection
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := after.range(updated.source, encoding)!
		assert after.view.text.offset(range.start, encoding)! == point
	}
	broken := changed.replace('y := x + 1', 'z := x')
	missing := editor.replace(id, broken)!
	assert missing.definition(id, broken.index('use(y)')? + 4) == none
	assert current.definition(id, point)? == updated
	assert old.definition(id, offset)? == link
	editor.close()!
	assert old.definition(id, offset)? == link
}

fn test_body_resolution_is_file_and_function_local() {
	mut store := &Store{}
	first := 'fn f(x int) { use(x) }\nfn g() { use(x) }'
	second := 'fn h() { use(x) }'
	a := store.open('untitled:a', 1, first)!
	b := store.open('untitled:b', 1, second)!
	mut files := analysis.Files.new(store)
	modules := [Module[FileId]{'app', [a, b]}]
	snapshot := files.snapshot(modules, none)!
	assert snapshot.definition(a, first.index('use(x)')? + 4) != none
	assert snapshot.definition(a, first.last_index('use(x)')? + 4) == none
	assert snapshot.definition(b, second.index('use(x)')? + 4) == none
}

fn test_guard_capture_edits_replace_only_current_snapshot_bindings() {
	content := 'fn f(seed int, err int) { if value := get(seed) {\n' +
		'call(fn [value] () { use(value) }) } else { use(err) } }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	offset := content.index('use(value)')? + 4
	link := old.definition(id, offset)?
	assert link.target.selection.start == content.index('value :=')?
	assert old.definition(id, content.index('use(err)')? + 4) == none
	changed := '// 中😀\n' + content.replace('[value]', '[]')
	current := editor.replace(id, changed)!
	assert current.definition(id, changed.index('use(value)')? + 4) == none
	assert old.definition(id, offset)? == link
	restored := '// 中😀\n' + content
	snapshot := editor.replace(id, restored)!
	point := restored.index('use(value)')? + 4
	updated := snapshot.definition(id, point)?
	assert updated.target.symbol.owner == link.target.symbol.owner
	assert updated.target.selection != link.target.selection
	editor.close()!
	assert snapshot.definition(id, point)? == updated
	assert old.definition(id, offset)? == link
}

fn test_guard_initializer_closures_capture_outer_instead_of_future_bindings() {
	content := 'fn f(value int) {\n' +
		'if value := fetch(fn [value] () int { init(value)\nreturn value })\n' +
		'{ success(value) } }'
	mut editor, snapshot := ProjectEditor.open(content, none)!
	id := editor.app
	inside := snapshot.definition(id, content.index('init(value)')? + 5)?
	assert inside.target.selection.start == content.index('value int')?
	outside := snapshot.definition(id, content.index('success(value)')? + 8)?
	assert outside.target.selection.start == content.index('if value :=')? + 3
}

fn test_body_module_bindings_rebuild_when_dependency_exports_change() {
	library := 'pub fn make() {}\npub struct Item {}'
	content := 'import lib as api\nfn f() { api.make()\n' +
		'cb := fn (p api.Item) api.Item { return p } }'
	mut editor, before := ProjectEditor.open(content, library)!
	app := editor.app
	lib := editor.library()!
	value := content.index('make()')?
	typ := content.index('Item')?
	first := before.definition(app, value)?
	second := before.definition(app, typ)?
	assert first.target.symbol.owner.file == lib
	assert second.target.symbol.owner.file == lib
	after := editor.replace(lib, library.replace('pub ', ''))!
	assert after.definition(app, value) == none
	assert after.definition(app, typ) == none
	assert before.definition(app, value)? == first
	assert before.definition(app, typ)? == second
	editor.close()!
	assert before.definition(app, value)? == first
}

fn test_body_type_edits_keep_generic_scope_and_old_snapshot_origins() {
	content := 'struct T {}\nfn f[T](x T) {\n' +
		'cb := fn [] [T](p T) T { return p }\nx as T }'
	mut editor, old := ProjectEditor.open(content, none)!
	id := editor.app
	inner := content.index('T) T')?
	link := old.definition(id, inner)?
	assert link.target.selection.start == content.index('[] [T]')? + 4
	changed := '// 中😀\n' + content.replace('[] [T]', '[] [U]')
	current := editor.replace(id, changed)!
	after := current.source(id)?
	point := changed.index('T) T')?
	updated := current.definition(id, point)?
	assert updated.target.selection.start == changed.index('f[T]')? + 2
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := after.range(updated.source, encoding)!
		assert after.view.text.offset(range.start, encoding)! == point
	}
	assert old.definition(id, inner)? == link
}
