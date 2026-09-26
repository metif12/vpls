module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.text { Edit, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

fn test_repairing_nested_call_preserves_following_function_and_snapshot() {
	source := 'fn run() {\r\n value := f(Item{value: "😀"}\r\n' +
		'}\r\nfn after() {}\r\n'
	mut store := Store.new()
	uri := 'untitled:recovery'
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len > 0
	old_shape := Shape.new(old.tree, [.function_declaration])
	old_functions := old_shape.texts[.function_declaration]
	assert old_functions.last() == 'fn after() {}'
	needle := '"😀"}'
	offset := source.index(needle)? + needle.len
	position := before.text.position(offset, .utf16)!
	edit := Edit{ range: Range{position, position}, text: ')' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	next_input := Lexed.new(after.text.content)
	next_model := SyntaxModel{ input: next_input, entry: .file }
	current := next_model.check()!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.function_declaration])
	functions := shape.texts[.function_declaration]
	assert functions.last() == old_functions.last()
	store.close(uri)!
	assert before.text.content == source
	assert old.tree.source == source
	assert current.tree.source == source.replace(needle, needle + ')')
}

fn test_capture_edit_keeps_outer_call_and_following_declaration() {
	source := 'fn run() { consume(fn [x] () { return x }, item.field) }\n' +
		'fn after() {}\n'
	mut store := Store.new()
	uri := 'untitled:captures'
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old_model := SyntaxModel{ input: input, entry: .file }
	old := old_model.check()!
	assert old.diagnostics.len == 0
	start := source.index('[x]')? + 1
	first := before.text.position(start, .utf16)!
	last := before.text.position(start + 1, .utf16)!
	edit := Edit{ range: Range{first, last}, text: 'mut x, shared guard' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	new_input := Lexed.new(after.text.content)
	model := SyntaxModel{ input: new_input, entry: .file }
	parsed := model.check()!
	assert parsed.diagnostics.len == 0
	kinds := [Kind.call_expression, .closure_bindings, .function_declaration]
	shape := Shape.new(parsed.tree, kinds)
	calls := shape.texts[.call_expression]
	expected := 'consume(fn [mut x, shared guard] () { return x }, item.field)'
	assert calls == [expected]
	assert shape.texts[.closure_bindings] == ['[mut x, shared guard]']
	functions := shape.texts[.function_declaration]
	assert functions.last() == 'fn after() {}'
	store.close(uri)!
	old_model.verify(old)
	assert old.tree.source == source
}
