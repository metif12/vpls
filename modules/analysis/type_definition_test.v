module analysis

import modules.hir { Span }
import modules.project { Module }
import modules.task { Cancellation }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn type_project(content string) (&Project, FileId) {
	mut store := &Store{}
	id := store.open('untitled:types', 1, content) or { panic(err) }
	view := store.view(id) or { panic(err) }
	mut registry := analysis.Files.new(store)
	source := registry.source(view) or { panic(err) }
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none) or { panic(err) }
	return snapshot, id
}

fn test_local_alias_chains_preserve_value_projections_and_namespace_boundaries() {
	header := 'struct Row {}\nstruct Box { item Row }\n' +
		'fn make() Row {}\nfn Row.make() Row {}\n'
	cases := {
		'first := make\ncopy := first\nvalue := copy()':     true
		'first := &input\ncopy := first\nvalue := *copy':    true
		'first := rows\ncopy := first\nvalue := copy[0]':    true
		'first := Box{}\ncopy := first\nvalue := copy.item': true
		'first := Row\ncopy := first\nvalue := copy.make()': false
		'first := make\nvalue := first':                     false
	}
	for statements, known in cases {
		content := header + 'fn f(input Row, rows []Row) {\n' +
			statements + '\nuse(value) }'
		snapshot, id := type_project(content)
		point := content.last_index('value')?
		link := snapshot.type_definition(id, point)
		assert (link != none) == known, statements
		target := link or { continue }
		assert target.target.selection.start == content.index('Row')?
	}
}

fn test_type_definition_preserves_aliases_and_projects_local_values() {
	content := 'struct Row {}\ntype Alias = Row\n' +
		'fn make() Alias { return Alias{} }\n' +
		'fn f(input &Row, rows []Row, table map[string]Alias) {\n' +
		'copied := input\nx := rows[0]\ny := table["key"]\n' +
		'z := make()\nuse(copied, x, y, z)\n' +
		'cb := fn [z] () { use(z) }\n}'
	snapshot, id := type_project(content)
	expected := {
		'input &':   'Row {}'
		'rows []':   'Row {}'
		'copied :=': 'Row {}'
		'copied,':   'Row {}'
		'x :=':      'Row {}'
		'x,':        'Row {}'
		'y :=':      'Alias ='
		'y,':        'Alias ='
		'z :=':      'Alias ='
		'z)':        'Alias ='
		'z]':        'Alias ='
		'Alias =':   'Alias ='
	}
	for query, declaration in expected {
		point := content.index(query)?
		link := snapshot.type_definition(id, point) or { panic(query) }
		assert link.source.start == point, query
		assert link.target.selection.start == content.index(declaration)?, query
		assert link.target.range.start <= link.target.selection.start
		assert link.target.selection.end <= link.target.range.end
	}
}

fn test_type_definition_handles_members_enum_and_generic_type_names() {
	content := 'struct Row {}\nstruct Base { child Row }\n' +
		'struct Box { Base }\ninterface Reader { item Row }\n' +
		'enum Color { red }\nfn f[T](b Box, r Reader, c Color) {\n' +
		'b.child\nr.item\nColor.red\nuse(c)\n}'
	snapshot, id := type_project(content)
	expected := {
		'child Row': 'Row {}'
		'child\n':   'Row {}'
		'item\n':    'Row {}'
		'red }':     'Color {'
		'red\n':     'Color {'
		'c)':        'Color {'
		'T]':        'T]'
	}
	for query, declaration in expected {
		link := snapshot.type_definition(id, content.index(query)?) or {
			panic(query)
		}
		assert link.target.selection.start == content.index(declaration)?, query
	}
}

fn test_type_definition_does_not_guess_unknown_or_callable_types() {
	content := 'struct Row {}\nfn make() Row {}\n' +
		'fn f[T](number int, unknown Missing, generic T) {\n' +
		'cb := make\nuse(number, unknown, generic, cb)\n' +
		'x := missing()\nuse(x)\nmake()\n}'
	snapshot, id := type_project(content)
	queries := [
		'make() Row',
		'make()',
		'number,',
		'unknown,',
		'generic,',
		'cb)',
		'x)',
		'missing()',
	]
	for query in queries {
		assert snapshot.type_definition(id, content.last_index(query)?) == none
	}
	assert snapshot.type_definition(id, -1) == none
	assert snapshot.type_definition(id, content.len) == none
}

fn test_type_definition_projects_guards_calls_and_container_aliases() {
	content := 'struct Row {}\ntype Rows = []Row\n' +
		'fn load() !Rows {}\nfn maybe() ?Row {}\n' +
		'fn f(pointer &Row, list Rows, opt ?Row) {\n' +
		'a := *pointer\nb := list[0]\nc := load()!\n' +
		'd := c[0]\ne := opt?\n' +
		'if value := maybe() { use(value) }\n' +
		'use(a, b, c, d, e) }'
	snapshot, id := type_project(content)
	expected := {
		'a,':     'Row {}'
		'b,':     'Row {}'
		'c,':     'Rows ='
		'd,':     'Row {}'
		'e)':     'Row {}'
		'value)': 'Row {}'
	}
	for query, declaration in expected {
		link := snapshot.type_definition(id, content.index(query)?) or {
			panic(query)
		}
		assert link.target.selection.start == content.index(declaration)?, query
	}
}

fn test_type_definition_respects_shadowing_ambiguity_and_recovery() {
	content := 'struct Row {}\nfn f(row Row) {\n' +
		'use(row)\n{ row := 1\nuse(row) }\n' +
		'cb := fn () { use(row) }\nuse(row)\n}'
	snapshot, id := type_project(content)
	first := content.index('use(row)')? + 4
	last := content.last_index('use(row)')? + 4
	assert snapshot.type_definition(id, first) != none
	assert snapshot.type_definition(id, last) != none
	inner := content.index('use(row) }')? + 4
	assert snapshot.type_definition(id, inner) == none
	closure := content.index('fn () { use(row)')? + 'fn () { use('.len
	assert snapshot.type_definition(id, closure) == none
	ambiguous := 'struct Row {}\nstruct Row {}\nfn f(x Row) { use(x) }'
	duplicate, duplicate_id := type_project(ambiguous)
	assert duplicate.type_definition(duplicate_id,
		ambiguous.last_index('x)')?) == none
	incomplete := 'struct Row {}\nfn f(x Row) { use(x'
	recovered, recovered_id := type_project(incomplete)
	assert recovered.type_definition(recovered_id, incomplete.len - 1) != none
}

fn test_navigation_at_declaration_names_does_not_bind_following_bodies() {
	content := 'struct Row {}\nfn make(x Row) Row { return x }'
	project, file := type_project(content)
	source := project.source(file)?
	row := content.index('Row')?
	function := content.index('make')?
	assert project.hover(file, row)?.signature() == 'struct Row'
	assert project.type_definition(file, row)? == project.definition(file, row)?
	assert project.type_definition(file, function) == none
	references := project.references(file, function)
	assert references.items.len == 1
	assert references.items[0].range.start == function
	for _, entry in source.queries.slots {
		assert entry.value.prepared == none
		assert entry.value.bound == none
	}
}

fn test_cached_names_use_the_current_request_for_deferred_type_lookup() {
	content := 'struct Row {}\nfn f() { seed := Row{}\nuse(seed) }'
	mut store := &Store{}
	id := store.open('untitled:deferred', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(view)!
	point := content.last_index('seed')?
	first := snapshot.type_definition(id, point)?
	mut token := &Cancellation{}
	files.cancel_with(token)
	snapshot = projects.project(view)!
	bound := snapshot.source(id)?.bind(Span{point, point}, snapshot.world)!
	target := bound.definition_at(point)?.target
	token.cancel()
	assert bound.local_type(target) == none
	if _ := snapshot.source(id)?.bind(Span{point, point}, snapshot.world) {
		assert false
	} else {
		assert err.msg() == 'request cancelled'
	}
	files.cancel_with(&Cancellation{})
	snapshot = projects.project(view)!
	assert snapshot.type_definition(id, point)? == first
}

fn test_substitutions_keep_callers_variants_and_old_snapshots_distinct() {
	library := 'pub struct Point { pub: x int }\n' +
		'pub struct Other { pub: y int }\n' +
		'pub struct Box[T] { pub: value T }\n' +
		'pub struct Pair[A, B] { left A\n right B }\n' +
		'pub type Pick[T] = Some(T) | Empty\n' +
		'pub fn unbox[T](box Box[T]) T { return box.value }\n' +
		'pub fn peel[A, B](p Pair[Box[A], Box[B]]) B { return B{} }\n' +
		'pub fn choose[T](a, b T) T { return a }'
	content := 'import lib as model\nfn run(b model.Box[model.Point], ' +
		'pair model.Pair[model.Box[model.Point], model.Box[model.Other]], ' +
		'p model.Pick[model.Other], choices []model.Pick[model.Point], ' +
		'a model.Point, z model.Other) {\n' +
		'first := model.unbox(b)\nuse(first.x)\nuse(b.value.x)\n' +
		'inner := model.peel(pair)\nuse(inner.y)\n' +
		'next := model.choose[model.Other](z, z)\nuse(next.y)\n' +
		'bad := model.choose(a, z)\nuse(bad.x)\n' +
		'match p { model.Pick.Some(v) { use(v.y) } else {} }\n' +
		'match choices { model.Pick.Some(u) { use(u.x) } else {} }\n' +
		'match p { model.Pick[model.Point].Some(w) { use(w.x) } else {} } }'
	mut store := &Store{}
	caller := store.open('untitled:generics', 1, content)!
	lib := store.set_disk('file:///types.v', library)!
	mut files := Files.new(store)
	view := store.view(caller)!
	app := Module[Source]{'app', [files.source(view)!]}
	dep := Module[Source]{'lib', [files.source(store.view(lib)!)!]}
	mut before := Project.new(view.revision, [app, dep], none)!
	expected := {
		'first.x': 'Point {'
		'value.x': 'Point {'
		'inner.y': 'Other {'
		'next.y':  'Other {'
		'v.y':     'Other {'
	}
	for query, name in expected {
		link := before.type_definition(caller, content.index(query)?)?
		assert link.target.symbol.owner.file == lib
		assert link.target.selection.start == library.index(name)?
	}
	for query in ['bad.x', 'w.x', 'u.x'] {
		point := content.index(query)? + query.last_index('.')? + 1
		assert before.definition(caller, point) == none
	}
	point := content.index('inner.y')?
	revised := library.replace('Box[A], Box[B]', 'Box[B], Box[A]')
	store.set_disk('file:///types.v', revised)!
	input := files.source(store.view(lib)!)!
	mut after := before.refresh(input.view.revision, [input])!
	current := after.type_definition(caller, point)?.target.selection
	previous := before.type_definition(caller, point)?.target.selection
	assert current.start == revised.index('Point {')?
	assert previous.start == library.index('Other {')?
	input_source := before.source(caller)?
	member := point + 'inner.'.len
	selector := MemberSelector.at(input_source, member, files.Control)?
	assert selector.complete(before, 8)!.candidates.map(it.name) == ['y']
	assert selector.complete(after, 8)!.candidates.map(it.name) == ['x']
	store.change(view.uri, 2, [Edit{ text: content + '\n' }], .utf16)!
	edited := files.source(store.view(caller)!)!
	latest := after.refresh(edited.view.revision, [edited])!
	if _ := selector.complete(latest, 8) {
		assert false
	} else {
		assert err.msg() == 'completion document has changed'
	}
}

fn test_enum_shorthand_uses_the_nearest_verified_context() {
	content := 'enum Tone { red blue }\nenum Light { red green }\n' +
		'struct Brush { tone ?Tone }\nfn blend[T](a T, b T) T { return a }\n' +
		'fn maybe(t ?Tone) !Tone { return .blue }\n' +
		'fn paint(mut t Tone, light Light) Tone {\n' +
		't = .blue\n brush := Brush{tone: .red}\n' +
		'mut local := Light.red\n local = .green\n maybe(.blue) or {}\n' +
		'if light == .green { blend(t, .red) }\n' +
		'match light { .red, .green {} else {} }\n' +
		'f := fn () ?Light { return .green }\n' +
		'use(.blue)\nreturn .red }\n' +
		'fn unknown(t ?Tone) { match t { .blue {} else {} } }'
	mut snapshot, id := type_project(content)
	expected := {
		'.blue\n brush': 'blue }'
		'.red}\n':       'red blue'
		'.blue }':       'blue }'
		'.green\n':      'green }'
		'.blue) or':     'blue }'
		'.green {':      'green }'
		'.red) }':       'red blue'
		'.red,':         'red green'
		'.green {}':     'green }'
		'.green }\n':    'green }'
		'.red }':        'red blue'
	}
	for spelling, declaration in expected {
		point := content.index(spelling)? + 1
		link := snapshot.definition(id, point) or { panic(spelling) }
		selection := link.target.selection
		assert selection.start == content.index(declaration)?, spelling
	}
	for marker in ['use(.blue)', '.blue {}'] {
		point := content.index(marker)? + marker.index('.')? + 1
		assert snapshot.definition(id, point) == none
	}
}
