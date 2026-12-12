module analysis

import modules.hir { Span }
import modules.testkit.semantic

fn test_signature_projects_grouped_discarded_mutable_and_variadic_slots() {
	content := '// Documentation.\n' +
		'fn target[T](_, a, b int, mut text string, rest ...T) !T {}\n' +
		'fn f() { target[int](1, 2, 3, text, 5, 6) }'
	project, id := semantic.single_file(content)!
	source := project.source(id)?
	point := content.last_index('6)')?
	site := source.call(point)?
	help := project.signature(site)?
	label := help.signature
	assert label == 'fn target[T](_, a, b int, mut text string, rest ...T) !T'
	assert help.doc_lines() == ['Documentation.']
	assert help.active? == 4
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
	project, id := semantic.single_file(content)!
	source := project.source(id)?
	expected := {
		'1)': 'fn (b Base) read(x int) int'
		'2)': 'fn Box.make(x int) Box'
		'3)': 'read(x int) int'
	}
	for query, label in expected {
		site := source.call(content.index(query)?)?
		help := project.signature(site)?
		assert help.signature == label
		assert help.parameters.len == 1
		assert help.active? == 0
	}
}

fn test_signature_and_hints_share_slots_after_a_struct_argument() {
	content := 'struct Pair { x int\n y int }\n' +
		'fn mix(pair Pair, count int) {}\nfn f() { mix(x: 1, y: 2, 7) }'
	project, id := semantic.single_file(content)!
	source := project.source(id)?
	at := content.index('7)')?
	site := source.call(at)?
	assert project.signature(site)?.active? == 1
	hints := project.inlay_hints(id, Span{0, content.len})!
	assert hints.len == 1
	hint := hints[0] as ParameterHint
	assert hint.slot == 1 && hint.offset == at
	assert hint.label == 'count'
}

fn test_signature_keeps_a_missing_parameter_at_its_comma() {
	header := 'fn target(left int,, right int)'
	content := header + ' {}\nfn f() { target(1, 2, 3) }'
	project, id := semantic.single_file(content)!
	source := project.source(id)?
	site := source.call(content.last_index('2,')?)?
	help := project.signature(site)?
	missing := header.index(',,')? + 1
	assert help.active? == 1
	assert help.parameters.len == 3
	assert help.parameters[1].start == missing
	assert help.parameters[1].end == missing
	assert help.parameters[2].name.text(header) == 'right'
}

fn test_signature_unknown_callees_shadowing_empty_and_incomplete_calls() {
	content := 'struct Box {}\nfn target() {}\n' +
		'fn f(target int) { target(1)\nBox(2)\nmissing(3) }\n' +
		'fn g() { target() }\nfn h() { target('
	project, id := semantic.single_file(content)!
	source := project.source(id)?
	for query in ['1)', '2)', '3)'] {
		site := source.call(content.index(query)?)?
		assert project.signature(site) == none
	}
	site := source.call(content.len)?
	help := project.signature(site)?
	assert help.signature == 'fn target()'
	assert help.parameters.len == 0
	assert help.active == none
	assert source.call(content.len + 1) == none
}

fn test_call_sites_remain_bound_to_the_source_snapshot_that_created_them() {
	content := 'fn target(value int) {}\nfn use() { target(1) }'
	before, id := semantic.single_file(content)!
	source := before.source(id)?
	site := source.call(content.last_index('1)')?)?
	after, _ := semantic.single_file(content.replace('target', 'renamed'))!
	assert after.signature(site) == none
	assert before.signature(site)?.signature == 'fn target(value int)'
}
