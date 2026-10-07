module analysis

import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { FileId, Store }

fn type_project(content string) (&Project, FileId) {
	mut store := Store.new()
	id := store.open('untitled:types', 1, content) or { panic(err) }
	view := store.view(id) or { panic(err) }
	file := File.new(view.text) or { panic(err) }
	mut registry := Registry.new(id)
	source := file.source(view, mut registry) or { panic(err) }
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs) or { panic(err) }
	return snapshot, id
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
		assert link.target.range().start <= link.target.selection.start
		assert link.target.selection.end <= link.target.range().end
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
