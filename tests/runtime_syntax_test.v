module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.text { Edit, Range }
import modules.vfs { Store }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

const runtime_source = 'struct Item implements Reader {\n' +
	'pub module_mut:\n volatile value int\n}\n' +
	'interface Reader { read[T](value T) !T }\n' +
	'fn (value Item) +(other Item) Item { return value }\n' +
	'fn work() {\n static mut count := 0\n shared state := create()\n' +
	" emit('😀')\n callback := |x| dump(x)\n" +
	' if mut a, b := fetch() {\n' +
	' lock state; rlock other { output <- a }\n }\n' +
	' value := sizeof[[]int\n' +
	' select { item := <-input { consume(item) } else {} }\n' +
	' spawn work()\n go work()\n' +
	' call(mut count, shared state, ...items)\n' +
	' object\n .method()\n goto done\n done: return\n}\nfn next() {}'

fn test_editor_repair_composes_all_selected_syntax_groups() {
	mut store := Store.new()
	uri := 'untitled:runtime-syntax'
	id := store.open(uri, 1, runtime_source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	old := Parse.file(input)!
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(old)
	assert old.diagnostics.len == 1
	assert old.diagnostics[0].expected == .right_bracket
	needle := 'sizeof[[]int'
	offset := runtime_source.index(needle)? + needle.len
	at := before.text.position(offset, .utf16)!
	edit := Edit{ range: Range{at, at}, text: ']()' }
	store.change(uri, 2, [edit], .utf16)!
	after := store.view(id)!
	current_input := Lexed.new(after.text.content)
	current := Parse.file(current_input)!
	current_model := SyntaxModel{ input: current_input, entry: .file }
	current_model.verify(current)
	current_model.deterministic(current)!
	assert current.diagnostics.len == 0
	expected := {
		Kind.implements_clause: 1
		.operator_name:         1
		.lambda_expression:     1
		.lock_expression:       1
		.lock_clause:           2
		.send_expression:       1
		.select_expression:     1
		.select_branch:         2
		.launch_expression:     2
		.guard_bindings:        1
		.goto_statement:        1
		.argument:              3
		.builtin_expression:    2
	}
	shape := Shape.new(current.tree, [.declaration_name])
	for kind, count in expected {
		assert shape.kinds.filter(it == kind).len == count, kind.str()
	}
	names := shape.texts[.declaration_name]
	assert names.last() == 'next'
	store.close(uri)!
	assert old.tree.source == runtime_source
	assert current.tree.source == runtime_source.replace(needle, needle + ']()')
}
