module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }

fn test_type_trees_survive_unicode_edits_and_document_close() {
	mut store := Store.new()
	uri := 'untitled:type'
	source := '/*😀*/ map[string]Box[T'
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.type_expression(input)!
	old_model := SyntaxModel{ input: input, entry: .type_expression }
	old_model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_bracket
	end := before.text.position(source.len, .utf16)!
	edit := Edit{ range: Range{end, end}, text: ']' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.type_expression(current_input)!
	model := SyntaxModel{ input: current_input, entry: .type_expression }
	model.verify(current)
	model.deterministic(current)!
	assert current.diagnostics.len == 0
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source + ']'
	mut found := false
	mut walk := current.tree.walk()
	for element in walk {
		if element.kind != .generic_type {
			continue
		}
		assert after.text.position(element.start, .utf16)! == Position{0, 18}
		assert element.text() == 'Box[T]'
		found = true
	}
	assert found
}
