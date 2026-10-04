module main

import modules.analysis { File }
import modules.ast { Children, Function }
import modules.hir { Registry, Surface, TypeRefs }
import modules.testkit.semantic { TypeModel }
import modules.text { Edit }
import modules.vfs { Store }

fn test_signature_type_references_follow_edits_and_keep_old_sources() {
	mut store := Store.new()
	uri := 'untitled:types'
	source := 'fn f(value map[string][]Item) !Item { return value }'
	id := store.open(uri, 1, source)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	file := File.new(view.text)!
	before := registry.update(Surface.lower(file.syntax.tree))!
	mut functions := Children.new[Function](file.syntax.tree.root())
	mut parameters := functions.next()?.parameters()
	parameter := parameters.next()?
	typ := parameter.typ()?
	refs := TypeRefs.lower(typ)
	assert TypeModel{typ.syntax}.verify(refs) == 4
	span := refs.origin(refs.root())
	assert source[span.start..span.end] == 'map[string][]Item'
	changed := '// 中😀\n' + source.replace('[]Item', '?Other')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	updated := File.new(store.view(id)!.text)!
	after := registry.update(Surface.lower(updated.syntax.tree))!
	assert before.ids == after.ids
	functions = Children.new[Function](updated.syntax.tree.root())
	parameters = functions.next()?.parameters()
	new_type := parameters.next()?.typ()?
	current := TypeRefs.lower(new_type)
	assert TypeModel{new_type.syntax}.verify(current) == 4
	assert current.origin(current.root()) != span
	assert current != refs
	store.close(uri)!
	assert TypeModel{typ.syntax}.verify(refs) == 4
	assert file.text.content == source
}

fn test_signature_type_recovery_matches_fresh_analysis() {
	mut store := Store.new()
	uri := 'untitled:type-edits'
	id := store.open(uri, 1, '')!
	sources := [
		'fn f(value []',
		'fn f(value []Item) {}',
		'type F = fn(mut State, cb fn(int) !string) ?bool',
		'type Choice = int | []string | fn() bool',
		'struct S { value [limit + 1]&Item }',
		'fn f() { value := Box[int]{} }',
	]
	expected := [1, 1, 1, 1, 1, 0]
	for version, source in sources {
		store.change(uri, i32(version + 2), [Edit{ text: source }], .utf16)!
		file := File.new(store.view(id)!.text)!
		roots, count := TypeModel.tree(file.syntax.tree)
		assert roots == expected[version] && count >= roots, source
		fresh := File.new(file.text)!
		fresh_roots, fresh_count := TypeModel.tree(fresh.syntax.tree)
		assert roots == fresh_roots && count == fresh_count
	}
}
