module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.testkit.syntax { Shape, SyntaxModel }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }

fn test_editor_repair_preserves_defer_body_and_old_tree() {
	mut store := &Store{}
	uri := 'untitled:effect'
	source := 'fn work() {\n defer(fn {\n' +
		"  release('😀')\n }\n assert ready, 'ok'\n}"
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := EntryPoint.file.parse(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_paren
	at := Position{1, 9}
	edit := Edit{ range: Range{at, at}, text: ')' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := EntryPoint.file.parse(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.defer_mode, .assert_statement])
	assert shape.texts[.defer_mode] == ['(fn)']
	assert shape.texts[.assert_statement] == ["assert ready, 'ok'"]
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace('defer(fn {', 'defer(fn) {')
}
