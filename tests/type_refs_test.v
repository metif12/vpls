module main

import modules.analysis { File }
import modules.ast { Children, Function }
import modules.hir { Registry, HeaderRefs }
import modules.testkit.semantic { TypeModel }
import modules.text { Edit }
import modules.vfs { Store }

fn test_signature_type_references_follow_edits_and_keep_old_sources() {
	mut store := &Store{}
	uri := 'untitled:types'
	source := 'fn f(value map[string][]Item) !Item { return value }'
	id := store.open(uri, 1, source)!
	mut registry := Registry{ file: id }
	view := store.view(id)!
	file := File.parse(view.text, .file)!
	before := registry.revise(file.syntax.tree)
	mut functions := Children.new[Function](file.syntax.tree.root())
	mut parameters := functions.next()?.parameters()
	parameter := parameters.next()?
	typ := parameter.typ()?
	refs := HeaderRefs.lower(typ)
	assert TypeModel{typ.syntax}.verify(refs) == 2
	span := refs.sites[1].selection
	assert source[span.start..span.end] == 'Item'
	changed := '// 中😀\n' + source.replace('[]Item', '?Other')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	updated := File.parse(store.view(id)!.text, .file)!
	after := registry.revise(updated.syntax.tree)
	assert !before.same_declarations(after)
	functions = Children.new[Function](updated.syntax.tree.root())
	parameters = functions.next()?.parameters()
	new_type := parameters.next()?.typ()?
	current := HeaderRefs.lower(new_type)
	assert TypeModel{new_type.syntax}.verify(current) == 2
	site := current.sites[1]
	assert site.id == 'Other'
	assert site.selection != span
	assert changed[site.selection.start..site.selection.end] == site.id
	assert current != refs
	store.close(uri)!
	assert TypeModel{typ.syntax}.verify(refs) == 2
	assert file.text.content == source
}

fn test_signature_type_recovery_matches_fresh_analysis() {
	mut store := &Store{}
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
		file := File.parse(store.view(id)!.text, .file)!
		roots, count := TypeModel.tree(file.syntax.tree)
		assert roots == expected[version], source
		fresh := File.parse(file.text, .file)!
		fresh_roots, fresh_count := TypeModel.tree(fresh.syntax.tree)
		assert roots == fresh_roots && count == fresh_count
	}
}
