module analysis

import modules.testkit.semantic
import modules.project { Module }
import modules.vfs { FileId, Store }

fn signature_project(content string) (&Project, FileId) {
	mut store := &Store{}
	id := store.open('untitled:signature', 1, content) or { panic(err) }
	view := store.view(id) or { panic(err) }
	file := semantic.file(.file, view.text) or { panic(err) }
	mut registry := analysis.Files.new(store)
	source := registry.source(view) or { panic(err) }
	inputs := [Module[Source]{'app', [source]}]
	return Project.new(view.revision, inputs, none) or { panic(err) }, id
}

fn test_signature_projects_grouped_discarded_mutable_and_variadic_slots() {
	content := '// Documentation.\n' +
		'fn target[T](_, a, b int, mut text string, rest ...T) !T {}\n' +
		'fn f() { target[int](1, 2, 3, text, 5, 6) }'
	project, id := signature_project(content)
	source := project.source(id)?
	point := content.last_index('6)')?
	site := source.call(point)?
	help := project.signature(site)?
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
	project, id := signature_project(content)
	source := project.source(id)?
	expected := {
		'1)': 'fn (b Base) read(x int) int'
		'2)': 'fn Box.make(x int) Box'
		'3)': 'read(x int) int'
	}
	for query, label in expected {
		site := source.call(content.index(query)?)?
		help := project.signature(site)?
		assert help.signature() == label
		assert help.parameters.len == 1
		assert help.active == 0
	}
}

fn test_signature_unknown_callees_shadowing_empty_and_incomplete_calls() {
	content := 'struct Box {}\nfn target() {}\n' +
		'fn f(target int) { target(1)\nBox(2)\nmissing(3) }\n' +
		'fn g() { target() }\nfn h() { target('
	project, id := signature_project(content)
	source := project.source(id)?
	for query in ['1)', '2)', '3)'] {
		site := source.call(content.index(query)?)?
		assert project.signature(site) == none
	}
	site := source.call(content.len)?
	help := project.signature(site)?
	assert help.signature() == 'fn target()'
	assert help.parameters.len == 0
	assert help.active == -1
	assert source.call(content.len + 1) == none
}

fn test_call_sites_remain_bound_to_the_source_snapshot_that_created_them() {
	content := 'fn target(value int) {}\nfn use() { target(1) }'
	before, id := signature_project(content)
	source := before.source(id)?
	site := source.call(content.last_index('1)')?)?
	after, _ := signature_project(content.replace('target', 'renamed'))
	assert after.signature(site) == none
	assert before.signature(site)?.signature() == 'fn target(value int)'
}
