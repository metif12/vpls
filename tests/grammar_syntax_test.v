module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.text { Edit, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

const grammar_source = '$if linux { fn platform() {} } ' +
	'$else { fn platform() {} }\n' +
	'struct Item[T] {\n@[required]\nvalue T\n}\n' +
	'__global (\n@[weak]\ncount int\n)\n' +
	'fn borrow[^a, T](value &^a T) &^a T { return value }\n' +
	'fn work[T](value T) {\n' +
	' values := [..]int[1, 2]\n' +
	' item := Item[int]{value: values[0]}\n' +
	' table := {"😀" value}\n' +
	' callback := fn (int) {}\n' +
	' match value { []int {} fn (int) int {} else {} }\n' +
	' $for field in T.fields { emit(value.$(field.name)) }\n' +
	' rows := sql db { select from Item where id > count limit 8 }!\n' +
	' asm volatile amd64 { mov rax, value ; =r (count) }\n' +
	'}\nfn next() {}'

fn test_incremental_edit_repairs_combined_grammar_without_mutating_snapshot() {
	mut store := Store.new()
	uri := 'untitled:grammar'
	id := store.open(uri, 1, grammar_source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	old_model := SyntaxModel{ input: input, entry: .file }
	old_model.verify(old)
	assert old.diagnostics.len > 0
	needle := '"😀"'
	offset := grammar_source.index(needle)? + needle.len
	position := before.text.position(offset, .utf16)!
	edit := Edit{ range: Range{position, position}, text: ':' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.file(current_input)!
	assert current.diagnostics.len == 0, current.diagnostics.str()
	model := SyntaxModel{ input: current_input, entry: .file }
	model.verify(current)
	model.deterministic(current)!
	expected := {
		Kind.comptime_if:     1
		.comptime_for:        1
		.comptime_member:     1
		.array_initializer:   1
		.map_expression:      1
		.map_entry:           1
		.bracket_application: 1
		.attribute_list:      2
		.lifetime:            3
		.sql_expression:      1
		.asm_expression:      1
		.asm_constraint:      1
	}
	shape := Shape.new(current.tree, [.function_declaration])
	for kind, count in expected {
		assert shape.kinds.filter(it == kind).len == count, kind.str()
	}
	functions := shape.texts[.function_declaration]
	assert functions.last() == 'fn next() {}'
	store.close(uri)!
	assert old.tree.source == grammar_source
	assert current.tree.source == grammar_source.replace(needle, needle + ':')
}
