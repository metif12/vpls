module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

fn test_editor_repair_preserves_else_and_old_control_tree() {
	mut store := Store.new()
	uri := 'untitled:control'
	source := 'fn choose() { return if ready {\n' +
		" emit('😀')\nelse { 0 }\n}"
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_brace
	at := Position{2, 0}
	edit := Edit{ range: Range{at, at}, text: '} ' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.file(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.if_expression])
	assert shape.texts[.if_expression].len == 1
	assert shape.kinds.filter(it == .block).len == 3
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace('else', '} else')
}
