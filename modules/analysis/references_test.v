module analysis

import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { FileId, Store }

fn reference_project(content string) (&Project, FileId) {
	mut store := Store.new()
	file := store.open('untitled:references', 1, content) or { panic(err) }
	view := store.view(file) or { panic(err) }
	mut registry := Registry.new(file)
	parsed := File.new(view.text) or { panic(err) }
	source := parsed.source(view, mut registry) or { panic(err) }
	modules := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, modules) or { panic(err) }
	return snapshot, file
}

fn (p &Project) check_sites(file FileId, content string,
	query string, expected []string) {
	offset := content.index(query) or { panic(query) }
	references := p.references(file, offset, true)
	mut starts := []int{}
	for slot in 0 .. references.len() {
		reference := references.get(slot)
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
	uses := p.references(file, offset, false)
	assert uses.len() == int_max(0, references.len() - 1), query
	assert references.in_file(FileId(999)).len() == 0
}

fn test_references_separate_shadowing_and_follow_explicit_capture_chains() {
	content := 'const value = 1\nfn f(value int) {\n' +
		'before(value)\n{ value := 2\ninner(value) }\n' +
		'cb := fn [value] () { use(value)\n' +
		'nested := fn [value] () { again(value) } }\n' +
		'missing := fn () { blocked(value) }\n' +
		'after(value) }\nfn g() { global(value + 1) }'
	project, file := reference_project(content)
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
	assert project.references(file, blocked, true).len() == 0
}

fn test_generic_parameter_identity_unifies_signatures_and_bodies() {
	content := 'struct Box[T] { item T }\n' +
		'fn f[T](x T) T { x as T\ncb := fn [] [U](v U) U { v as U }\n' +
		'other := fn [] [T](v T) T { v as T }\nreturn x }'
	project, file := reference_project(content)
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
	project, file := reference_project(content)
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

fn test_references_keep_distinct_names_in_a_shared_item_and_ignore_ambiguity() {
	content := 'struct Pair { left, right int }\n' +
		'fn f(p Pair) { p.left\np.right }\n' +
		'const value = 1\nconst value = 2\nfn g() { use(value) }'
	project, file := reference_project(content)
	project.check_sites(file, content, 'left,', ['left,', 'left\n'])
	project.check_sites(file, content, 'right int', ['right int', 'right }'])
	assert project.references(file, content.index('value)')?, true).len() == 0
	assert project.references(file, -1, true).len() == 0
	assert project.references(file, content.len, true).len() == 0
	assert project.references(FileId(999), 0, true).len() == 0
}

fn test_reference_index_keeps_many_same_spelling_declarations_separate() {
	mut content := ''
	mut offsets := []int{}
	for index in 0 .. 2048 {
		prefix := 'fn function_${index}('
		offsets << content.len + prefix.len
		content += prefix + 'value int) { use(value) }\n'
	}
	snapshot, file := reference_project(content)
	for offset in offsets {
		references := snapshot.references(file, offset, true)
		assert references.len() == 2
		assert references.get(0).range.start == offset
		assert references.get(1).range.start == offset + 17
	}
}

fn test_operator_declaration_has_one_reference_range_for_multiple_tokens() {
	content := 'struct List {}\nfn (x List) [] (index int) int { return 0 }'
	snapshot, file := reference_project(content)
	point := content.index('[]')?
	left := snapshot.definition(file, point)?
	right := snapshot.definition(file, point + 1)?
	assert left == right
	assert left.source.start == point
	assert left.source.end == point + 2
	references := snapshot.references(file, point + 1, true)
	assert references.len() == 1
	assert references.get(0).range == left.source
	assert snapshot.references(file, point, false).len() == 0
}

fn test_embedded_alias_methods_require_a_declaration_on_the_embedded_alias() {
	content := 'struct Row { value int\ncallback fn() }\n' +
		'fn (x Row) read() {}\nstruct Inner { Row }\n' +
		'type Alias = Inner\nfn (x Alias) own() {}\n' +
		'struct Outer { Alias }\nfn f(x Outer) {\n' +
		'x.read()\nx.own()\nx.Alias.read()\nx.value\nx.callback() }'
	snapshot, file := reference_project(content)
	inherited := content.index('read()\nx.own')?
	assert snapshot.references(file, inherited, true).len() == 0
	methods := ['read() {}', 'read()\nx.value']
	snapshot.check_sites(file, content, 'read() {}', methods)
	own := ['own() {}', 'own()\nx.Alias']
	snapshot.check_sites(file, content, 'own() {}', own)
	fields := ['value int', 'value\nx.callback']
	snapshot.check_sites(file, content, 'value int', fields)
	callbacks := ['callback fn', 'callback() }']
	snapshot.check_sites(file, content, 'callback fn', callbacks)
}
