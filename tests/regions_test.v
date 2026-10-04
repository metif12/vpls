module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { Store }

fn test_initializer_dependency_edits_preserve_old_project_origins() {
	mut store := Store.new()
	library := 'pub struct Item {}\npub fn make() {}'
	lib := store.set_disk('file:///region-lib.v', library)!
	content := '// 中😀\nimport lib as api\n' +
		'const cb = fn (p api.Item) api.Item { return p }\n' +
		'struct Box[T] { value T = make[T]() }'
	app := store.open('untitled:regions', 1, content)!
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
	store.set_disk(dependency.view.uri, library.replace('pub ', ''))!
	updated := store.view(lib)!
	changed := File.new(updated.text)!.source(updated, mut lr)!
	reused := client.reuse(store.view(app)!)?
	modules := [
		Module[Source]{'app', [reused]},
		Module[Source]{'lib', [changed]},
	]
	after := Project.new(reused.view.revision, modules)!
	assert after.definition(app, point) == none
	assert after.definition(app, generic_point)? == generic
	assert before.definition(app, point)? == link
	store.close(client.view.uri)!
	assert before.definition(app, point)? == link
}

fn test_array_field_role_edits_rebind_without_modifying_old_snapshots() {
	mut store := Store.new()
	content := 'fn f(index int) { xs := []int{len: index} }'
	id := store.open('untitled:array', 1, content)!
	mut registry := Registry.new(id)
	mut view := store.view(id)!
	before := File.new(view.text)!.source(view, mut registry)!
	inputs := [Module[Source]{'app', [before]}]
	old := Project.new(before.view.revision, inputs)!
	point := content.last_index('index')?
	link := old.definition(id, point)?
	assert link.target.selection.start == content.index('index int')?
	changed := '// 中😀\n' + content.replace('len:', 'init:')
	store.change(before.view.uri, 2, [Edit{ text: changed }], .utf16)!
	view = store.view(id)!
	after := File.new(view.text)!.source(view, mut registry)!
	modules := [Module[Source]{'app', [after]}]
	current := Project.new(after.view.revision, modules)!
	assert current.definition(id, changed.last_index('index')?) == none
	assert old.definition(id, point)? == link
	restored := changed.replace('init:', 'len:')
	store.change(before.view.uri, 3, [Edit{ text: restored }], .utf16)!
	view = store.view(id)!
	latest := File.new(view.text)!.source(view, mut registry)!
	last := [Module[Source]{'app', [latest]}]
	fresh := Project.new(latest.view.revision, last)!
	updated := fresh.definition(id, restored.last_index('index')?)?
	assert updated.target.symbol.owner == link.target.symbol.owner
	assert updated.target.selection.start == restored.index('index int')?
}
