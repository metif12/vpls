module main

import modules.analysis { File }
import modules.hir { Registry, Surface }
import modules.syntax { Kind }
import modules.text { Edit, Snapshot }
import modules.vfs { Store }

fn test_declarations_follow_vfs_edits_without_mutating_old_maps() {
	mut store := Store.new()
	uri := 'untitled:items'
	source := 'struct S { value int }\nfn f() int { return 1 }'
	file_id := store.open(uri, 1, source)!
	mut registry := Registry.new(file_id)
	initial := store.view(file_id)!
	file := File.new(initial.text)!
	before := registry.update(Surface.lower(file.syntax.tree))!
	changed := '// 中😀\n' + source.replace('return 1', 'return 200')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(file_id)!
	updated := File.new(current.text)!
	after := registry.update(Surface.lower(updated.syntax.tree))!
	assert before.surface.items == after.surface.items
	assert before.ids == after.ids
	assert before.surface.origins != after.surface.origins
	store.close(uri)!
	store.open(uri, 1, 'fn replacement() {}')!
	latest := store.view(file_id)!
	replacement := File.new(latest.text)!
	replaced := registry.update(Surface.lower(replacement.syntax.tree))!
	assert replaced.ids[0] !in before.ids
	assert replaced.origin(before.ids.last()) == none
	assert file.text.content == source
	assert updated.text.content == changed
	for slot, id in before.ids {
		assert before.origin(id)? == before.surface.origins[slot]
		assert after.origin(id)? == after.surface.origins[slot]
	}
}

fn test_declaration_snapshot_matches_a_fresh_analysis_after_edits() {
	mut store := Store.new()
	id := store.open('untitled:cold', 1, 'fn start() {}')!
	mut registry := Registry.new(id)
	sources := [
		'fn start() {}\nstruct S { x int }',
		'fn start() { nested := fn () { } }\nstruct S { x int }',
		'fn start(x string) !int { return 0 }',
		'\$if linux { fn start() {} } \$else { fn start() {} }',
		'fn incomplete(x []',
	]
	for version, source in sources {
		edit := Edit{ text: source }
		store.change('untitled:cold', i32(version + 2), [edit], .utf16)!
		view := store.view(id)!
		file := File.new(view.text)!
		warm := registry.update(Surface.lower(file.syntax.tree))!
		mut fresh := Registry.new(id)
		cold := fresh.update(Surface.lower(file.syntax.tree))!
		assert warm.surface == cold.surface
		assert registry.update(Surface.lower(file.syntax.tree))!.ids == warm.ids
	}
}

fn test_declaration_classification_is_independent_of_imported_enum_names() {
	content := '#flag linux -pthread\nimport os\ntype Alias = int\n' +
		'fn f() { type Local = Alias }'
	file := File.new(Snapshot.new(content)!)!
	assert file.syntax.diagnostics.len == 0
	surface := Surface.lower(file.syntax.tree)
	expected := [
		Kind.directive,
		Kind.import_declaration,
		Kind.type_declaration,
		Kind.function_declaration,
	]
	assert surface.items.map(it.kind) == expected
	assert surface.imports[1].path == 'os'
}
