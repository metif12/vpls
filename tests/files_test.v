module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.testkit.syntax { SyntaxModel }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }

fn test_file_recovery_survives_editor_repairs_and_close() {
	mut store := &Store{}
	uri := 'untitled:file'
	source := 'module demo\nfn first() {\n' +
		"emit('😀')\nfn second() {}"
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := EntryPoint.file.parse(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_brace
	at := Position{3, 0}
	edit := Edit{ range: Range{at, at}, text: '}\n' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := EntryPoint.file.parse(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace('fn second', '}\nfn second')
	mut names := []string{}
	mut walk := current.tree.walk()
	for element in walk {
		if element.kind == .declaration_name {
			names << element.text()
		}
	}
	assert names == ['first', 'second']
}
