module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

fn test_editor_repair_preserves_match_branches_and_old_tree() {
	mut store := Store.new()
	uri := 'untitled:match'
	source := 'fn choose(value int) int {\n return match value {\n' +
		" 0 { emit('😀')\n else { 1 }\n }\n}"
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_brace
	at := Position{3, 0}
	edit := Edit{ range: Range{at, at}, text: '}\n' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.file(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	shape := Shape.new(current.tree, [.match_pattern])
	assert shape.texts[.match_pattern] == ['0']
	assert shape.kinds.filter(it == .match_branch).len == 2
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace(' else', '}\n else')
}
