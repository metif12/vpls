module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { SyntaxModel }
import modules.text { Edit, Position, Range }
import modules.vfs { Store }

fn test_member_repair_preserves_previous_snapshot_and_later_enum() {
	mut store := Store.new()
	uri := 'untitled:aggregate'
	source := "struct State {\n label string = '😀'\n" +
		' data struct { value []\n' +
		'enum Status { ready; done }'
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 3
	at := Position{2, 23}
	edit := Edit{ range: Range{at, at}, text: 'int }\n}' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.file(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	mut kinds := []Kind{}
	mut declarations := current.tree.root().children()
	for item in declarations {
		if item.kind != .token {
			kinds << item.kind
		}
	}
	assert kinds == [Kind.struct_declaration, .enum_declaration]
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == source.replace('[]', '[]int }\n}')
}
