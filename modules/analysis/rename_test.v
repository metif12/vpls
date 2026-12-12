module analysis

import modules.lexer { Identifier }
import modules.testkit.semantic { LocalModel }

fn test_local_rename_preserves_shadowing_and_nested_captures() {
	content := 'fn f(value int) { before(value)\n' +
		'{ value := 2\ninner(value) }\n' +
		'cb := fn [value] () { use(value)\n' +
		'nested := fn [value] () { again(value) } }\nafter(value) }'
	expected := [
		'value int',
		'value)\n{',
		'value] () { use',
		'value)\nnested',
		'value] () { again',
		'value) } }',
		'value) }',
	]
	model := LocalModel.new(content)!
	source := model.project.source(model.id)?
	point := content.index('value int')?
	target := source.local(point, none)?.prepare_rename(model.file) or {
		panic('${content}: ${err}')
	}
	name := Identifier.new('renamed')!
	ranges := target.edits(name)!
	assert ranges.len == expected.len
	for slot, query in expected {
		offset := if slot == expected.len - 1 {
			content.last_index(query)?
		} else {
			content.index(query)?
		}
		assert ranges[slot].start == offset
	}
	changed := model.verify(ranges, name)!
	assert changed.contains('value := 2\ninner(value)')
	assert changed.contains('fn [renamed]')
}

fn test_local_rename_rejects_both_directions_of_capture_and_duplicates() {
	conflicts := [
		'fn f(value int, other int) { use(value) }',
		'fn f(value int) { { other := 1\nuse(value) } }',
		'fn f(value int) { use(other) }',
		'fn f(value int) { other := 1 }',
		'fn f(value int) { cb := fn [value] (other int) { use(value) } }',
		'fn f(value int) { cb := fn [value] () { use(other) } }',
	]
	name := Identifier.new('other')!
	for content in conflicts {
		model := LocalModel.new(content)!
		source := model.project.source(model.id)?
		point := content.index('value')?
		target := source.local(point, none)?.prepare_rename(model.file)!
		if _ := target.edits(name) {
			assert false, content
		}
	}
}

fn test_local_rename_allows_disjoint_bindings_and_predeclaration_uses() {
	cases := [
		'fn f(value int) { use(items.map(it + value)) }',
		'fn f(value int) { use(items.filter(it > value)) }',
		'fn f() { use(other)\nvalue := 1\nuse(value) }',
		'fn f() { { other := 1\nuse(other) }\nvalue := 1\nuse(value) }',
		'fn f(value int) { { other := 1\nuse(other) }\nuse(value) }',
	]
	name := Identifier.new('other')!
	for content in cases {
		model := LocalModel.new(content)!
		source := model.project.source(model.id)?
		point := content.index('value')?
		target := source.local(point, none)?.prepare_rename(model.file)!
		ranges := target.edits(name)!
		model.verify(ranges, name)!
	}
}

fn test_local_rename_refuses_unknown_references_and_opaque_syntax() {
	bodies := [
		'cb := fn () { use(value) }',
		"js'console.log(value)'",
		'value := 2\nuse(value)',
		'\$if debug { use(value) }',
		'asm amd64 { nop }',
		'\n#inject value\n',
		'use(value',
		"println('unterminated)",
	]
	for body in bodies {
		content := 'fn f(value int) { ${body} }'
		model := LocalModel.new(content)!
		source := model.project.source(model.id)?
		point := content.index('value')?
		binding := source.local(point, none) or { continue }
		if _ := binding.prepare_rename(model.file) {
			assert false, content
		}
	}
}

fn test_local_rename_handles_keyword_escapes_interpolation_and_receivers() {
	content := 'struct Row {}\nfn (row Row) f(@type int) {\n' +
		"println('中😀 \${@type} \${row}')\n}"
	model := LocalModel.new(content)!
	source := model.project.source(model.id)?
	point := content.index('@type')?
	target := source.local(point, none)?.prepare_rename(model.file) or {
		panic('${content}: ${err}')
	}
	name := Identifier.new('value')!
	ranges := target.edits(name)!
	assert ranges.len == 2
	model.verify(ranges, name)!
	receiver_at := content.index('row Row')?
	binding := source.local(receiver_at, none)?
	receiver := binding.prepare_rename(model.file)!
	renamed := Identifier.new('self')!
	assert receiver.edits(renamed)!.len == 2
	model.verify(receiver.edits(renamed)!, renamed)!
}

fn test_local_rename_covers_loop_guard_receive_and_implicit_boundaries() {
	cases := {
		'fn f() { for value in items { use(value) } }':                2
		'fn f() { if value := maybe() { use(value) } }':               2
		'fn f() { select { value := <-ch { use(value) } } }':          2
		'fn f(value int) { use([]int{len: 2, init: value + index}) }': 2
	}
	name := Identifier.new('renamed')!
	for content, count in cases {
		model := LocalModel.new(content)!
		source := model.project.source(model.id)?
		point := content.index('value')?
		target := source.local(point, none)?.prepare_rename(model.file)!
		ranges := target.edits(name)!
		assert ranges.len == count, content
		model.verify(ranges, name)!
	}
}

fn test_local_rename_rejects_reserved_names_and_implicit_capture() {
	content := 'fn f(value int) { use([]int{len: 2, init: value + index}) }'
	model := LocalModel.new(content)!
	source := model.project.source(model.id)?
	target := source.local(5, none)?.prepare_rename(model.file)!
	for input in ['index', 'int', 'map', 'thread', 'Upper', '_value'] {
		name := Identifier.new(input)!
		if _ := target.edits(name) {
			assert false, input
		}
	}
	keyword := Identifier.new('@type')!
	model.verify(target.edits(keyword)!, keyword)!
}

fn test_local_rename_refuses_nonlocals_and_mismatched_text_snapshots() {
	content := 'const value = 1\nfn f() { use(value) }'
	model := LocalModel.new(content)!
	source := model.project.source(model.id)?
	point := content.index('value')?
	assert source.local(point, none) == none
	other := LocalModel.new('fn f(value int) { use(value) }')!
	other_source := other.project.source(other.id)?
	if _ := other_source.local(5, none)?.prepare_rename(model.file) {
		assert false
	}
	for position in [-1, 0, 10, 1000] {
		assert other_source.local(position, none) == none, position.str()
	}
}

fn test_rename_rejects_incomplete_syntax_coverage() {
	content := 'fn f(value int) { use(value) }'
	model := LocalModel.new(content)!
	source := model.project.source(model.id)?
	outlined := semantic.file(.declarations, model.file.text)!
	source.local(5, none)?.prepare_rename(outlined) or { return }
	assert false
}
