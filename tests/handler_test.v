module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.testkit.syntax { Shape, SyntaxModel }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }

fn test_editor_repair_preserves_handler_and_following_function() {
	mut store := &Store{}
	uri := 'untitled:handler'
	source := 'fn work() {\n value := fetch() or {\n' +
		" emit('😀')\nfn next() {}"
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := EntryPoint.file.parse(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 2
	at := Position{3, 0}
	edit := Edit{ range: Range{at, at}, text: '}\n}\n' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := EntryPoint.file.parse(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.declaration_name])
	assert shape.texts[.declaration_name] == ['work', 'next']
	assert shape.kinds.filter(it == .or_expression).len == 1
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace('fn next', '}\n}\nfn next')
}
