module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

fn test_editor_repairs_global_group_and_preserves_public_function() {
	mut store := Store.new()
	uri := 'untitled:globals'
	source := "__global (\n title = '😀'\n" +
		' callback fn (int) int = fn (x int) int { return x }\n' +
		'pub fn next() {}'
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_paren
	at := Position{3, 0}
	edit := Edit{ range: Range{at, at}, text: ')\n' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.file(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.declaration_name])
	assert shape.texts[.declaration_name] == ['title', 'callback', 'next']
	assert shape.kinds.filter(it == .global_binding).len == 2
	assert shape.kinds.filter(it == .function_expression).len == 1
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace('pub fn', ')\npub fn')
}
