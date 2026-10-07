module analysis

import modules.hir { Registry }
import modules.project { Module }
import modules.text { Snapshot }
import modules.vfs { FileId, Store }

fn signature_project(content string) (&Project, &File, FileId) {
	mut store := Store.new()
	id := store.open('untitled:signature', 1, content) or { panic(err) }
	view := store.view(id) or { panic(err) }
	file := File.new(view.text) or { panic(err) }
	mut registry := Registry.new(id)
	source := file.source(view, mut registry) or { panic(err) }
	inputs := [Module[Source]{'app', [source]}]
	return Project.new(view.revision, inputs) or { panic(err) }, file, id
}

fn test_signature_projects_grouped_discarded_mutable_and_variadic_slots() {
	content := '// Documentation.\n' +
		'fn target[T](_, a, b int, mut text string, rest ...T) !T {}\n' +
		'fn f() { target[int](1, 2, 3, text, 5, 6) }'
	project, parsed, id := signature_project(content)
	point := content.last_index('6)')?
	target := project.call(id, parsed, point)?
	help := target.signature(parsed)!
	label := help.signature()
	assert label == 'fn target[T](_, a, b int, mut text string, rest ...T) !T'
	assert help.documentation() == 'Documentation.'
	assert help.active == 4
	expected := ['_', 'a', 'b', 'mut text string', 'rest ...T']
	for slot, span in help.parameters {
		assert label[span.start..span.end] == expected[slot]
	}
	assert help.parameters.len == expected.len
}

fn test_signature_resolves_methods_static_functions_and_interface_members() {
	content := 'struct Base {}\nstruct Box { Base }\n' +
		'fn (b Base) read(x int) int { return x }\n' +
		'fn Box.make(x int) Box { return Box{} }\n' +
		'interface Reader { read(x int) int }\n' +
		'fn f(box Box, reader Reader) { box.read(1)\n' +
		'Box.make(2)\nreader.read(3) }'
	project, parsed, id := signature_project(content)
	expected := {
		'1)': 'fn (b Base) read(x int) int'
		'2)': 'fn Box.make(x int) Box'
		'3)': 'read(x int) int'
	}
	for query, label in expected {
		target := project.call(id, parsed, content.index(query)?)?
		help := target.signature(parsed)!
		assert help.signature() == label
		assert help.parameters.len == 1
		assert help.active == 0
	}
}

fn test_signature_unknown_callees_shadowing_empty_and_incomplete_calls() {
	content := 'struct Box {}\nfn target() {}\n' +
		'fn f(target int) { target(1)\nBox(2)\nmissing(3) }\n' +
		'fn g() { target() }\nfn h() { target('
	project, parsed, id := signature_project(content)
	for query in ['1)', '2)', '3)'] {
		assert project.call(id, parsed, content.index(query)?) == none
	}
	target := project.call(id, parsed, content.len)?
	help := target.signature(parsed)!
	assert help.signature() == 'fn target()'
	assert help.parameters.len == 0
	assert help.active == -1
	other := File.new(Snapshot.new(content)!)!
	assert project.call(id, other, content.len) == none
	if _ := target.signature(other) {
		assert false
	}
}
