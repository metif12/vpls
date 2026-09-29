module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { Store, View }

fn local_source(view View, mut registry Registry) !Source {
	file := File.new(view.text)!
	return file.source(view, mut registry)
}

fn test_body_edits_keep_old_project_links_and_update_current_locations() {
	mut store := Store.new()
	content := 'fn f(x int) { y := x\nuse(y) }'
	id := store.open('untitled:body', 1, content)!
	mut registry := Registry.new(id)
	before := local_source(store.view(id)!, mut registry)!
	modules := [Module[Source]{'app', [before]}]
	old := Project.new(before.view.revision, modules)!
	offset := content.index('use(y)')? + 4
	link := old.definition(id, offset)?
	assert link.target.selection.start == content.index('y :=')?
	changed := '// 中😀\n' + content.replace('y := x', 'y := x + 1')
	store.change(before.view.uri, 2, [Edit{ text: changed }], .utf16)!
	after := local_source(store.view(id)!, mut registry)!
	inputs := [Module[Source]{'app', [after]}]
	current := Project.new(after.view.revision, inputs)!
	point := changed.index('use(y)')? + 4
	updated := current.definition(id, point)?
	assert updated.target.owner == link.target.owner
	assert updated.target.selection != link.target.selection
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		range := after.range(updated.source, encoding)!
		assert after.view.text.offset(range.start, encoding)! == point
	}
	broken := changed.replace('y := x + 1', 'z := x')
	store.change(before.view.uri, 3, [Edit{ text: broken }], .utf16)!
	recovered := local_source(store.view(id)!, mut registry)!
	last := [Module[Source]{'app', [recovered]}]
	missing := Project.new(recovered.view.revision, last)!
	assert missing.definition(id, broken.index('use(y)')? + 4) == none
	assert current.definition(id, point)? == updated
	assert old.definition(id, offset)? == link
	store.close(before.view.uri)!
	assert old.definition(id, offset)? == link
}

fn test_body_resolution_is_file_and_function_local() {
	mut store := Store.new()
	first := 'fn f(x int) { use(x) }\nfn g() { use(x) }'
	second := 'fn h() { use(x) }'
	a := store.open('untitled:a', 1, first)!
	b := store.open('untitled:b', 1, second)!
	mut ra := Registry.new(a)
	mut rb := Registry.new(b)
	left := local_source(store.view(a)!, mut ra)!
	right := local_source(store.view(b)!, mut rb)!
	modules := [Module[Source]{'app', [left, right]}]
	snapshot := Project.new(left.view.revision, modules)!
	assert snapshot.definition(a, first.index('use(x)')? + 4) != none
	assert snapshot.definition(a, first.last_index('use(x)')? + 4) == none
	assert snapshot.definition(b, second.index('use(x)')? + 4) == none
}
