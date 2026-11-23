module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.testkit.syntax { SyntaxModel }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }

fn test_trees_survive_unicode_edits_and_closed_documents() {
	mut store := &Store{}
	uri := 'untitled:expression'
	id := store.open(uri, 1, "'😀 \${f(x' ")!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := EntryPoint.expression.parse(input)!
	SyntaxModel{ input: input }.verify(old)
	assert old.diagnostics.len > 0
	edit := Edit{Range{Position{0, 9}, Position{0, 9}}, ')}'}
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := EntryPoint.expression.parse(current_input)!
	assert current.diagnostics.len == 0
	SyntaxModel{ input: current_input }.verify(current)
	store.close(uri)!
	assert old.tree.source == "'😀 \${f(x' "
	assert current.tree.source == "'😀 \${f(x)}' "
	mut walk := current.tree.walk()
	call := walk.seek(.call_expression)?
	range := after.text.range(call.start, call.end, .utf16)!
	assert range == Range{Position{0, 6}, Position{0, 10}}
	assert walk.seek(.call_expression) == none
}

fn test_generated_arithmetic_has_independent_expected_values() {
	for source, expected in {
		'2 + 3 * 4 - 5': i64(9)
		'(2 + 3) * 4':   i64(20)
		'8 - 3 - 2':     i64(3)
		'6 * (7 - 2)':   i64(30)
	} {
		input := Lexed.new(source)
		parsed := EntryPoint.expression.parse(input)!
		model := SyntaxModel{ input: input }
		model.verify(parsed)
		model.deterministic(parsed)!
		assert SyntaxModel.evaluate(parsed.tree.root())! == expected
	}
}
