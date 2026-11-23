module main

import modules.testkit.semantic
import modules.hir { Registry, Surface }
import modules.syntax { Kind }
import modules.text { Edit, Snapshot }
import modules.vfs { Store }

fn test_declarations_follow_vfs_edits_without_mutating_old_maps() {
	mut store := &Store{}
	uri := 'untitled:items'
	source := 'struct S { value int }\nfn f() int { return 1 }'
	file_id := store.open(uri, 1, source)!
	mut registry := Registry{ file: file_id }
	initial := store.view(file_id)!
	file := semantic.file(.file, initial.text)!
	before := registry.revise(file.syntax.tree)
	changed := '// 中😀\n' + source.replace('return 1', 'return 200')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(file_id)!
	updated := semantic.file(.file, current.text)!
	after := registry.revise(updated.syntax.tree)
	assert before.surface.items == after.surface.items
	assert before.same_declarations(after)
	assert before.surface.origins != after.surface.origins
	store.close(uri)!
	store.open(uri, 1, 'fn replacement() {}')!
	latest := store.view(file_id)!
	replacement := semantic.file(.file, latest.text)!
	replaced := registry.revise(replacement.syntax.tree)
	assert before.item(replaced.id(0)) == none
	assert replaced.origin(before.id(before.surface.items.len - 1)) == none
	assert file.text.content == source
	assert updated.text.content == changed
	for slot in 0 .. before.surface.items.len {
		id := before.id(slot)
		assert before.origin(id)? == before.surface.origins[slot]
		assert after.origin(id)? == after.surface.origins[slot]
	}
}

fn test_declaration_snapshot_matches_a_fresh_analysis_after_edits() {
	mut store := &Store{}
	id := store.open('untitled:cold', 1, 'fn start() {}')!
	mut registry := Registry{ file: id }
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
		file := semantic.file(.file, view.text)!
		warm := registry.revise(file.syntax.tree)
		mut fresh := Registry{ file: id }
		cold := fresh.revise(file.syntax.tree)
		semantic.ItemModel.compare(warm.surface, cold.surface)
		assert warm.surface.origins == cold.surface.origins
		again := registry.revise(file.syntax.tree)
		assert again.same_declarations(warm)
	}
}

fn test_declaration_classification_is_independent_of_imported_enum_names() {
	content := '#flag linux -pthread\nimport os\ntype Alias = int\n' +
		'fn f() { type Local = Alias }'
	file := semantic.file(.file, Snapshot.new(content)!)!
	assert file.syntax.diagnostics.len == 0
	surface := Surface.lower(file.syntax.tree)
	expected := [
		Kind.import_declaration,
		Kind.type_declaration,
		Kind.function_declaration,
	]
	assert surface.items.map(it.kind) == expected
	assert surface.imports[0].path == 'os'
}
