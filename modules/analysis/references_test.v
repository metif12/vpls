module analysis

import modules.testkit.semantic
import modules.hir
import modules.resolve { MemberSite }
import modules.lexer { Identifier }
import modules.project { Module, SourceSelection }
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
	projects.install(SourceSelection{}.membership([inputs]))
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

fn test_global_references_follow_reads_and_writes_across_modules() {
	body := 'import lib as _\nfn update() { counter = counter + 1 }'
	library := '__global counter int'
	editor, project := semantic.ProjectEditor.open(body, library)!
	file := editor.library()!
	at := library.index('counter')?
	found := project.references(file, at)
	uses := found.in_file(editor.app).items
	starts := [body.index('counter =')?, body.index('counter +')?]
	assert uses.map(it.range.start) == starts
	assert uses[0].kind == .modification
	assert uses[1].kind == .reference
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

fn test_instantiated_members_use_only_types_at_resolved_calls() {
	content := [
		'struct First {}',
		'struct Second {}',
		'struct Unused {}',
		'struct Dispatch {}',
		'fn (mut f First) append() {}',
		'fn (mut s Second) append() {}',
		'fn (mut u Unused) append() {}',
		'fn Dispatch.collect[T](mut x T) { x.append() }',
		'fn forward[T](mut x T) { Dispatch.collect[T](mut x) }',
		'fn run(mut a First, mut b Second) {',
		'  Dispatch.collect(mut a)',
		'  forward(mut b)',
		'  forward(mut b)',
		'}',
	].join('\n')
	project, file := semantic.single_file(content)!
	call := content.index('append() }')?
	first := content.index('append() {}')?
	second := content.index_after('append() {}', first + 1)?
	unused := content.index_after('append() {}', second + 1)?
	for at in [first, second] {
		hits := project.references(file, at).items
		assert hits.map(it.range.start) == [at, call]
	}
	assert project.references(file, unused).items.len == 1
	site := project.definition_site(file, call)? as MemberSite
	symbols := project.members(site).symbols
	mut targets := symbols.map(project.declared(it)?.selection.start)
	targets.sort()
	assert targets == [first, second]
	root := project.declared(site.body.owner.symbol())?
	mut calls := CallHierarchy{ root: root, direction: .outgoing }
	calls.collect(project)!
	callees := calls.finish()
	assert callees.len == 2
	assert callees.all(it.sites == [site.selection])
	for symbol in symbols {
		callee := project.declared(symbol)?
		mut callers := CallHierarchy{ root: callee, direction: .incoming }
		callers.collect(project)!
		incoming := callers.finish()
		assert incoming.len == 1
		assert incoming[0].function.symbol == root.symbol
		assert incoming[0].sites == [site.selection]
		name := Identifier.new('push')!
		if _ := project.rename(symbol, name) {
			assert false
		}
	}
}

fn test_member_instances_follow_body_edits_across_files() {
	mut store := &Store{}
	template := 'fn apply[T](x T) { x.read() }'
	types := 'struct Leaf {}\nfn (l Leaf) read() {}'
	unused := 'fn unused[T]() { apply(Leaf{}) }'
	file := store.open('untitled:types', 1, types)!
	work := store.open('untitled:template', 1, template)!
	uri := 'untitled:caller'
	caller := store.open(uri, 1, unused)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	group := Module[FileId]{'app', [file, work, caller]}
	projects.install(SourceSelection{}.membership([[group]]))
	at := types.index('read')?
	before := projects.project(store.view(file)!)!
	assert before.references(file, at).items.len == 1
	active := Edit{ text: 'fn use(x Leaf) { apply(x) }' }
	store.change(uri, 2, [active], .utf16)!
	during := projects.project(store.view(file)!)!
	found := during.references(file, at)
	uses := found.in_file(work).items
	assert uses.map(it.range.start) == [template.index('read')?]
	store.change(uri, 3, [Edit{ text: unused }], .utf16)!
	after := projects.project(store.view(file)!)!
	assert after.references(file, at).items.len == 1
	assert before.references(file, at).items.len == 1
	assert during.references(file, at) == found
}

fn test_recursive_generic_calls_terminate_and_preserve_receiver_bindings() {
	content := [
		'struct Leaf {}',
		'fn (l Leaf) read() {}',
		'struct Box[T] { value T }',
		'fn (b Box[T]) visit() { b.value.read() }',
		'fn loop[T](x T) { x.read()',
		'  loop(x)',
		'  loop([x])',
		'}',
		'fn use(b Box[Leaf]) { b.visit()',
		'  loop(b.value)',
		'}',
	].join('\n')
	project, file := semantic.single_file(content)!
	at := content.index('read() {}')?
	visit := content.index('read() }')?
	loop := content.index('read()\n')?
	found := project.references(file, at)
	assert found.items.map(it.range.start) == [at, visit, loop]
}

fn test_generic_method_reached_through_an_independent_module() {
	model := [
		'module model',
		'pub struct Leaf {}',
		'pub fn (l Leaf) read() {}',
		'pub struct Box[T] { pub: value T }',
		'pub fn (b Box[T]) visit() { b.value.read() }',
	].join('\n')
	helper := 'module helper\npub fn apply[T](x T) { x.visit() }'
	main := 'import model\nimport helper\n' +
		'fn run(x model.Box[model.Leaf]) { helper.apply(x) }'
	mut store := &Store{}
	lib := store.set_disk('untitled:model', model)!
	util := store.set_disk('untitled:helper', helper)!
	app := store.open('untitled:app', 1, main)!
	modules := [
		Module[FileId]{'model', [lib]},
		Module[FileId]{'helper', [util]},
		Module[FileId]{'app', [app]},
	]
	mut files := Files.new(store)
	snapshot := files.snapshot(modules, none)!
	read := model.index('read')?
	uses := snapshot.references(lib, read)
	expected := [read, model.last_index('read')?]
	assert uses.items.map(it.range.start) == expected
	caller := helper.index('visit')?
	link := snapshot.definition(util, caller)?
	assert link.target.selection.start == model.index('visit')?
	name := Identifier.new('walk')!
	changed := snapshot.rename(link.target.symbol, name)!
	assert changed.items.len == 2
	assert changed.in_file(util).items[0].range == link.source
}

fn test_generic_enum_results_bind_shorthand_members_in_each_return_slot() {
	code := [
		'enum Tone { low }',
		'fn one[T]() T { return .low }',
		'fn pair[T]() (int, T) { return 1, .low }',
		'fn run() { _ = one[Tone]()',
		'  _, _ = pair[Tone]()',
		'}',
	].join('\n')
	snapshot, file := semantic.single_file(code)!
	first := code.index('low }')?
	one := code.index('.low')? + 1
	pair := code.last_index('.low')? + 1
	uses := snapshot.references(file, first)
	assert uses.items.map(it.range.start) == [first, one, pair]
}

fn test_file_scoped_references_preserve_the_workspace_result() {
	mut store := &Store{}
	symbol := store.set_disk('untitled:decl', 'fn target() {}')!
	body := 'fn use() { target() }'
	first := store.set_disk('untitled:first', body)!
	second := store.set_disk('untitled:second', body)!
	group := Module[FileId]{'app', [symbol, first, second]}
	mut files := Files.new(store)
	snapshot := files.snapshot([group], none)!
	site := snapshot.definition_site(symbol, 3)?
	hits := snapshot.usages(site, first)
	assert hits.items.map(it.file) == [first]
	assert snapshot.occurrences == none
	unread := snapshot.source(second)?.queries
	assert unread.prepared(hir.BodyId(1)) == none
	full := snapshot.references(symbol, 3)
	assert full.items.map(it.file) == [symbol, first, second]
	cached := snapshot.usages(site, second)
	assert cached == full.in_file(second)
	assert snapshot.references(symbol, 3) == full
}

fn test_recursive_type_rotation_keeps_static_and_dependent_calls_ordered() {
	names := ['First', 'Second', 'Third']
	mut lines := []string{}
	for name in names {
		lines << 'struct ${name} {}'
		lines << 'fn (x ${name}) read() {}'
	}
	lines << [
		'fn rotate[T, U, V](x T, y U, z V) {',
		'  First{}.read()',
		'  x.read()',
		'  First{}.read()',
		'  rotate(y, z, x)',
		'}',
		'fn run() { rotate(First{}, Second{}, Third{}) }',
	]
	code := lines.join('\n')
	snapshot, file := semantic.single_file(code)!
	at := code.index('rotate[')?
	function := snapshot.definition(file, at)?.target.symbol
	root := snapshot.declared(function)?
	mut hierarchy := CallHierarchy{ root: root, direction: .outgoing }
	hierarchy.collect(snapshot)!
	calls := hierarchy.finish()
	assert calls.len == 4
	before := code.index('First{}.read')? + 'First{}.'.len
	generic := code.index('x.read')? + 2
	after := code.last_index('First{}.read')? + 'First{}.'.len
	assert calls[0].sites.map(it.start) == [before, generic, after]
	assert calls[1].sites.map(it.start) == [generic]
	assert calls[2].sites.map(it.start) == [generic]
	assert calls[3].function.symbol == function
}
