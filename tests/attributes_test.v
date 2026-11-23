module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.testkit.syntax { Shape, SyntaxModel }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }

fn test_editor_repairs_attribute_without_detaching_its_declaration() {
	mut store := &Store{}
	uri := 'untitled:attributes'
	source := "@[deprecated(msg: '改用😀'\n" +
		'pub fn old() {}\n@[inline]\nfn next() {}'
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := EntryPoint.file.parse(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 2
	at := Position{0, 24}
	edit := Edit{ range: Range{at, at}, text: ')]' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := EntryPoint.file.parse(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.declaration_name, .attribute_argument])
	assert shape.texts[.declaration_name] == ['old', 'next']
	assert shape.texts[.attribute_argument] == ["msg: '改用😀'"]
	mut declarations := current.tree.root().children()
	assert declarations.next()?.text().starts_with('@[deprecated(')
	assert declarations.next()?.text() == '@[inline]\nfn next() {}'
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace("😀'", "😀')]")
}
