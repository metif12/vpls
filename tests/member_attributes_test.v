module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

fn test_editor_repairs_field_attribute_and_retains_old_tree() {
	mut store := Store.new()
	uri := 'untitled:member-attributes'
	source := "struct Item {\n value string @[json: '😀'\n}\nfn next() {}"
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_bracket
	at := Position{1, 26}
	edit := Edit{ range: Range{at, at}, text: ']' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.file(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.field_declaration, .declaration_name])
	assert shape.texts[.field_declaration] == ["value string @[json: '😀']"]
	assert shape.texts[.declaration_name] == ['Item', 'value', 'next']
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace("😀'", "😀']")
}
