module analysis

import modules.hir { Span }
import modules.testkit.semantic { ProjectModel }

fn test_signature_projects_grouped_discarded_mutable_and_variadic_slots() {
	content := '// Documentation.\n' +
		'fn target[T](_, a, b int, mut text string, rest ...T) !T {}\n' +
		'fn f() { target[int](1, 2, 3, text, 5, 6) }'
	project, id := ProjectModel.single(content)!
	source := project.source(id)?
	point := content.last_index('6)')?
	site := source.call(point)?
	help := site.signature(project)?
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
	project, id := ProjectModel.single(content)!
	source := project.source(id)?
	expected := {
		'1)': 'fn (b Base) read(x int) int'
		'2)': 'fn Box.make(x int) Box'
		'3)': 'read(x int) int'
	}
	for query, label in expected {
		site := source.call(content.index(query)?)?
		help := site.signature(project)?
		assert help.signature == label
		assert help.parameters.len == 1
		assert help.active? == 0
	}
}

fn test_signature_and_hints_share_slots_after_a_struct_argument() {
	content := 'struct Pair { x int\n y int }\n' +
		'fn mix(pair Pair, count int) {}\nfn f() { mix(x: 1, y: 2, 7) }'
	project, id := ProjectModel.single(content)!
	source := project.source(id)?
	at := content.index('7)')?
	site := source.call(at)?
	assert site.signature(project)?.active? == 1
	hints := project.inlay_hints(id, Span{0, content.len})!
	assert hints.len == 1
	hint := hints[0] as ParameterHint
	assert hint.slot == 1 && hint.offset == at
	assert hint.label == 'count'
}

fn test_nested_hints_keep_outer_slots_across_range_boundaries() {
	content := [
		'fn inner(number int) int { return number }',
		'fn outer(left int, right int) {}',
		'fn run() { outer(inner(1), inner(2)) }',
	].join('\n')
	project, id := ProjectModel.single(content)!
	range := Span{0, content.len}
	hints := project.inlay_hints(id, range)!
	labels := ['left', 'number', 'right', 'number']
	assert hints.map(it.label) == labels
	for hint in hints {
		window := Span{hint.offset, hint.offset + 1}
		assert project.inlay_hints(id, window)! == [hint]
	}
}

fn test_signature_keeps_a_missing_parameter_at_its_comma() {
	header := 'fn target(left int,, right int)'
	content := header + ' {}\nfn f() { target(1, 2, 3) }'
	project, id := ProjectModel.single(content)!
	source := project.source(id)?
	site := source.call(content.last_index('2,')?)?
	help := site.signature(project)?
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
	project, id := ProjectModel.single(content)!
	source := project.source(id)?
	for query in ['1)', '2)', '3)'] {
		site := source.call(content.index(query)?)?
		assert site.signature(project) == none
	}
	site := source.call(content.len)?
	help := site.signature(project)?
	assert help.signature == 'fn target()'
	assert help.parameters.len == 0
	assert help.active == none
	assert source.call(content.len + 1) == none
}

fn test_call_sites_remain_bound_to_the_source_snapshot_that_created_them() {
	content := 'fn target(value int) {}\nfn use() { target(1) }'
	before, id := ProjectModel.single(content)!
	source := before.source(id)?
	site := source.call(content.last_index('1)')?)?
	after, _ := ProjectModel.single(content.replace('target', 'renamed'))!
	assert site.signature(after) == none
	assert site.signature(before)?.signature == 'fn target(value int)'
}
