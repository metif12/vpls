module analysis

import modules.testkit.semantic
import modules.hir
import modules.project { Membership, Module }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn test_reference_cache_updates_changed_files_and_preserves_old_results() {
	mut store := &Store{}
	declaration := 'fn target() {}'
	caller := 'fn use() { target() }'
	target := store.open('untitled:target', 1, declaration)!
	call := store.open('untitled:caller', 1, caller)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	inputs := [Module[FileId]{'app', [target, call]}]
	projects.install(Membership.from([inputs]))
	before := projects.project(store.view(target)!)!
	symbol := before.definition(target, 3)?.target.symbol
	original := before.declaration_references(symbol)
	assert original.items.len == 2
	for version in 2 .. 10 {
		content := '\n'.repeat(version) + caller
		edit := Edit{ text: content }
		store.change('untitled:caller', version, [edit], .utf16)!
	}
	current := projects.project(store.view(target)!)!
	assert current.occurrences?.pending.keys() == [call]
	updated := current.declaration_references(symbol)
	offset := caller.index('target')? + 9
	assert updated.in_file(call).items[0].range.start == offset
	assert before.declaration_references(symbol) == original
	edit := Edit{ text: 'fn replaced() {}' }
	store.change('untitled:target', 2, [edit], .utf16)!
	replaced := projects.project(store.view(target)!)!
	assert replaced.occurrences == none
	assert replaced.references(call, offset).items.len == 0
}

fn test_declaration_reference_selection_does_not_reuse_a_local_cache_entry() {
	content := 'fn f(value int) int { return value }'
	mut snapshot, id := semantic.single_file(content)!
	offset := content.last_index('value')?
	local := snapshot.definition(id, offset)?.target.symbol
	assert snapshot.references(id, offset).items.len == 2
	assert snapshot.declaration_references(local).items.len == 0
}

fn test_reference_candidates_keep_conditional_and_global_regions_local() {
	content := 'fn target() int { return 1 }\n' +
		'$if linux { fn use() int { return target() } }\n' +
		'__global ( used int = target() )\n' +
		'fn unrelated() { missing() }\n'
	mut snapshot, id := semantic.single_file(content)!
	source := snapshot.source(id)?
	source.region(hir.Span{0, content.len})!
	point := content.index('target()')?
	assert snapshot.references(id, point).items.len == 3
	root := source.queries.cached(hir.BodyId(0))?
	assert root.value.prepared == none
	assert root.value.bound == none
}

fn (p &Project) check_sites(file FileId, content string,
	query string, expected []string) {
	offset := content.index(query) or { panic(query) }
	references := p.references(file, offset)
	mut starts := []int{}
	for slot in 0 .. references.items.len {
		reference := references.items[slot]
		assert reference.file == file
		starts << reference.range.start
	}
	mut wanted := []int{}
	for name in expected {
		wanted << content.index(name) or { panic(name) }
	}
	starts.sort()
	wanted.sort()
	assert starts == wanted, query
	uses := references.items.filter(it.kind in [.reference, .call])
	assert uses.len == int_max(0, references.items.len - 1), query
	assert references.in_file(FileId(999)).items.len == 0
}

fn test_references_separate_shadowing_and_follow_explicit_capture_chains() {
	content := 'const value = 1\nfn f(value int) {\n' +
		'before(value)\n{ value := 2\ninner(value) }\n' +
		'cb := fn [value] () { use(value)\n' +
		'nested := fn [value] () { again(value) } }\n' +
		'missing := fn () { blocked(value) }\n' +
		'after(value) }\nfn g() { global(value + 1) }'
	project, file := semantic.single_file(content)!
	parameters := [
		'value int',
		'value)\n{',
		'value] () { use',
		'value)\nnested',
		'value] () { again',
		'value) } }',
		'value) }\nfn',
	]
	project.check_sites(file, content, 'value int', parameters)
	project.check_sites(file, content, 'value :=', ['value :=', 'value) }\ncb'])
	project.check_sites(file, content, 'value =', ['value =', 'value + 1)'])
	blocked := content.index('value) }\nafter')?
	assert project.references(file, blocked).items.len == 0
}

fn test_reference_search_keeps_nested_field_headers_during_recovery() {
	content := 'struct Item {}\n__global cb = fn ()| {\n' +
		'x := struct { field Item'
	query, id := semantic.single_file(content)!
	offset := content.last_index('Item')?
	declaration := content.index('Item')?
	assert query.definition(id, offset)?.target.selection.start == declaration
	ranges := query.references(id, offset).items.map(it.range.start)
	assert ranges == [declaration, offset]
}

fn test_generic_parameter_identity_unifies_signatures_and_bodies() {
	content := 'struct Box[T] { item T }\n' +
		'fn f[T](x T) T { x as T\ncb := fn [] [U](v U) U { v as U }\n' +
		'other := fn [] [T](v T) T { v as T }\nreturn x }'
	project, file := semantic.single_file(content)!
	function := ['T](x', 'T) T { x', 'T { x', 'T\ncb']
	project.check_sites(file, content, 'T](x', function)
	project.check_sites(file, content, 'T] {', ['T] {', 'T }'])
	closure := ['U](v', 'U) U', 'U { v', 'U }']
	project.check_sites(file, content, 'U](v', closure)
	shadow := ['T](v', 'T) T { v', 'T { v', 'T }\nreturn']
	project.check_sites(file, content, 'T](v', shadow)
}

fn test_references_preserve_alias_member_and_embedding_declarations() {
	content := 'struct Base { value int }\n' +
		'fn (b Base) read() Base { return b }\n' +
		'type Alias = Base\nstruct Box { Base }\n' +
		'fn f(x Box, y Alias) { x.value\ny.value\n' +
		'x.Base.value\nBox{value: 1}\nx.read().value }'
	project, file := semantic.single_file(content)!
	fields := [
		'value int',
		'value\ny',
		'value\nx.Base',
		'value\nBox',
		'value:',
		'value }',
	]
	project.check_sites(file, content, 'value int', fields)
	project.check_sites(file, content, 'read()', ['read() Base', 'read().'])
	project.check_sites(file, content, 'Alias =', ['Alias =', 'Alias)'])
	project.check_sites(file, content, 'Base.value', ['Base }', 'Base.value'])
	base := ['Base {', 'Base) read', 'Base { return', 'Base\nstruct', 'Base }']
	project.check_sites(file, content, 'Base { value', base)
}

fn test_reference_sets_distinguish_escaped_field_names() {
	content := 'struct Row { type int\n @type string }\n' +
		'fn f(r Row) { _ := Row{type: r.type, @type: r.@type} }'
	project, file := semantic.single_file(content)!
	plain := ['type int', 'type:', 'type,']
	escaped := ['@type string', '@type:', '@type}']
	project.check_sites(file, content, 'type,', plain)
	project.check_sites(file, content, '@type}', escaped)
}

fn test_references_keep_distinct_names_in_a_shared_item_and_ignore_ambiguity() {
	content := 'struct Pair { left, right int }\n' +
		'fn f(p Pair) { p.left\np.right }\n' +
		'const value = 1\nconst value = 2\nfn g() { use(value) }'
	project, file := semantic.single_file(content)!
	project.check_sites(file, content, 'left,', ['left,', 'left\n'])
	project.check_sites(file, content, 'right int', ['right int', 'right }'])
	assert project.references(file, content.index('value)')?).items.len == 0
	assert project.references(file, -1).items.len == 0
	assert project.references(file, content.len).items.len == 0
	assert project.references(FileId(999), 0).items.len == 0
}

fn test_reference_index_keeps_many_same_spelling_declarations_separate() {
	mut content := ''
	mut offsets := []int{}
	for index in 0 .. 2048 {
		prefix := 'fn function_${index}('
		offsets << content.len + prefix.len
		content += prefix + 'value int) { use(value) }\n'
	}
	snapshot, file := semantic.single_file(content)!
	for offset in offsets {
		references := snapshot.references(file, offset)
		assert references.items.len == 2
		assert references.items[0].range.start == offset
		assert references.items[1].range.start == offset + 17
	}
}

fn test_operator_declaration_has_one_reference_range_for_multiple_tokens() {
	content := 'struct List {}\nfn (x List) [] (index int) int { return 0 }'
	snapshot, file := semantic.single_file(content)!
	point := content.index('[]')?
	left := snapshot.definition(file, point)?
	right := snapshot.definition(file, point + 1)?
	assert left == right
	assert left.source.start == point
	assert left.source.end == point + 2
	references := snapshot.references(file, point + 1)
	assert references.items.len == 1
	assert references.items[0].range == left.source
	assert snapshot.references(file, point).items.all(it.kind != .reference)
}

fn test_embedded_alias_methods_require_a_declaration_on_the_embedded_alias() {
	content := 'struct Row { value int\ncallback fn() }\n' +
		'fn (x Row) read() {}\nstruct Inner { Row }\n' +
		'type Alias = Inner\nfn (x Alias) own() {}\n' +
		'struct Outer { Alias }\nfn f(x Outer) {\n' +
		'x.read()\nx.own()\nx.Alias.read()\nx.value\nx.callback() }'
	snapshot, file := semantic.single_file(content)!
	inherited := content.index('read()\nx.own')?
	assert snapshot.references(file, inherited).items.len == 0
	methods := ['read() {}', 'read()\nx.value']
	snapshot.check_sites(file, content, 'read() {}', methods)
	own := ['own() {}', 'own()\nx.Alias']
	snapshot.check_sites(file, content, 'own() {}', own)
	fields := ['value int', 'value\nx.callback']
	snapshot.check_sites(file, content, 'value int', fields)
	callbacks := ['callback fn', 'callback() }']
	snapshot.check_sites(file, content, 'callback fn', callbacks)
}

fn test_reference_prefilter_preserves_recovered_declarations() {
	content := 'enum Code { 7alue2 = 1 }'
	mut snapshot, id := semantic.single_file(content)!
	point := content.index('alue2')?
	assert snapshot.definition(id, point) != none
	found := snapshot.references(id, point)
	assert found.items.len == 1
	assert found.items[0].range == hir.Span{point, point + 'alue2'.len}
}

fn test_method_references_distinguish_declaration_names_and_recursive_uses() {
	content := 'struct Timer {}\nstruct View {}\n' +
		'fn (t Timer) key_down() { t.key_down() }\n' +
		'fn (v View) key_down() {}\nfn key_down() {}\n' +
		'fn use(t Timer) { t.key_down()\nkey_down() }'
	project, file := semantic.single_file(content)!
	method := ['key_down() { t.', 'key_down() }\nfn (v', 'key_down()\nkey']
	project.check_sites(file, content, 'key_down() { t.', method)
	project.check_sites(file, content, 'key_down() {}\nfn key',
		['key_down() {}\nfn key'])
}
