module main

import modules.lexer { Kind, Lexed }
import modules.parser { Parse, ParseBuffer }
import modules.syntax
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
import modules.text { Edit, Position, Range, Snapshot }
import modules.vfs { Store }

struct Repair {
	at       Position
	insert   string
	errors   int
	expected ?Kind
}

fn (r Repair) apply(source string, corrected string) !&Parse {
	uri := 'untitled:repair'
	mut store := &Store{}
	id := store.open(uri, 1, source)!
	before := store.view(id)!
	input := Lexed.new(before.text.content)
	model := SyntaxModel{input, .file}
	old := model.check()!
	assert old.diagnostics.len == r.errors
	if kind := r.expected {
		assert old.diagnostics[0].expected == kind
	}

	edit := Edit{Range{r.at, r.at}, r.insert}
	store.change(uri, 2, [edit], .utf16)!
	updated := Lexed.new(store.view(id)!.text.content)
	current := SyntaxModel{updated, .file}.check()!
	assert current.diagnostics.len == 0
	mut buffer := ParseBuffer{}
	revised := buffer.revise(old, updated.source)!
	assert revised.Diagnostics == current.Diagnostics
	assert Shape.same(revised.tree, current.tree)
	store.close(uri)!
	assert old.tree.source == source
	assert current.tree.source == corrected
	return current
}

fn test_member_repair_preserves_previous_snapshot_and_later_enum() {
	source := "struct State {\n label string = '😀'\n" +
		' data struct { value []\n' +
		'enum Status { ready; done }'
	repair := Repair{Position{2, 23}, 'int }\n}', 3, none}
	current := repair.apply(source, source.replace('[]', '[]int }\n}'))!
	mut kinds := []syntax.Kind{}
	for node in current.tree.root().children() {
		if node.kind != .token { kinds << node.kind }
	}
	assert kinds == [syntax.Kind.struct_declaration, .enum_declaration]
}

fn test_editor_repairs_attribute_without_detaching_its_declaration() {
	source := "@[deprecated(msg: '改用😀'\n" +
		'pub fn old() {}\n@[inline]\nfn next() {}'
	repair := Repair{Position{0, 24}, ')]', 2, none}
	current := repair.apply(source, source.replace("😀'", "😀')]"))!
	shape := Shape.new(current.tree, [.declaration_name, .attribute_argument])
	assert shape.texts[.declaration_name] == ['old', 'next']
	assert shape.texts[.attribute_argument] == ["msg: '改用😀'"]
	mut declarations := current.tree.root().children()
	assert declarations.next()?.text().starts_with('@[deprecated(')
	assert declarations.next()?.text() == '@[inline]\nfn next() {}'
}

fn test_editor_repairs_closure_bindings_without_changing_old_tree() {
	source := 'fn work() {\n callback := fn [value (item int) int {\n' +
		" emit('😀')\n return item\n }\n}\nfn next() {}"
	repair := Repair{Position{1, 22}, ']', 1, Kind.right_bracket}
	current := repair.apply(source, source.replace('[value ', '[value] '))!
	shape := Shape.new(current.tree, [.declaration_name, .closure_binding])
	assert shape.texts[.declaration_name] == ['work', 'next']
	assert shape.texts[.closure_binding] == ['value']
	assert shape.kinds.filter(it == .function_expression).len == 1
}

fn test_editor_repair_preserves_else_and_old_control_tree() {
	source := 'fn choose() { return if ready {\n' +
		" emit('😀')\nelse { 0 }\n}"
	repair := Repair{Position{2, 0}, '} ', 1, Kind.right_brace}
	current := repair.apply(source, source.replace('else', '} else'))!
	shape := Shape.new(current.tree, [.if_expression])
	assert shape.texts[.if_expression].len == 1
	assert shape.kinds.filter(it == .block).len == 3
}

fn test_editor_repair_preserves_defer_body_and_old_tree() {
	source := 'fn work() {\n defer(fn {\n' +
		"  release('😀')\n }\n assert ready, 'ok'\n}"
	repair := Repair{Position{1, 9}, ')', 1, Kind.right_paren}
	corrected := source.replace('defer(fn {', 'defer(fn) {')
	current := repair.apply(source, corrected)!
	shape := Shape.new(current.tree, [.defer_mode, .assert_statement])
	assert shape.texts[.defer_mode] == ['(fn)']
	assert shape.texts[.assert_statement] == ["assert ready, 'ok'"]
}

fn test_file_recovery_survives_editor_repairs_and_close() {
	source := 'module demo\nfn first() {\n' +
		"emit('😀')\nfn second() {}"
	repair := Repair{Position{3, 0}, '}\n', 1, Kind.right_brace}
	corrected := source.replace('fn second', '}\nfn second')
	current := repair.apply(source, corrected)!
	shape := Shape.new(current.tree, [.declaration_name])
	assert shape.texts[.declaration_name] == ['first', 'second']
}

fn test_editor_repairs_global_group_and_preserves_public_function() {
	source := "__global (\n title = '😀'\n" +
		' callback fn (int) int = fn (x int) int { return x }\n' +
		'pub fn next() {}'
	repair := Repair{Position{3, 0}, ')\n', 1, Kind.right_paren}
	current := repair.apply(source, source.replace('pub fn', ')\npub fn'))!
	shape := Shape.new(current.tree, [.declaration_name])
	assert shape.texts[.declaration_name] == ['title', 'callback', 'next']
	assert shape.kinds.filter(it == .global_binding).len == 2
	assert shape.kinds.filter(it == .function_expression).len == 1
}

fn test_editor_repair_preserves_handler_and_following_function() {
	source := 'fn work() {\n value := fetch() or {\n' +
		" emit('😀')\nfn next() {}"
	repair := Repair{Position{3, 0}, '}\n}\n', 2, none}
	current := repair.apply(source, source.replace('fn next', '}\n}\nfn next'))!
	shape := Shape.new(current.tree, [.declaration_name])
	assert shape.texts[.declaration_name] == ['work', 'next']
	assert shape.kinds.filter(it == .or_expression).len == 1
}

fn test_editor_repair_preserves_match_branches_and_old_tree() {
	source := 'fn choose(value int) int {\n return match value {\n' +
		" 0 { emit('😀')\n else { 1 }\n }\n}"
	repair := Repair{Position{3, 0}, '}\n', 1, Kind.right_brace}
	current := repair.apply(source, source.replace(' else', '}\n else'))!
	shape := Shape.new(current.tree, [.match_pattern])
	assert shape.texts[.match_pattern] == ['0']
	assert shape.kinds.filter(it == .match_branch).len == 2
}

fn test_editor_repairs_field_attribute_and_retains_old_tree() {
	source := "struct Item {\n value string @[json: '😀'\n}\nfn next() {}"
	repair := Repair{Position{1, 26}, ']', 1, Kind.right_bracket}
	current := repair.apply(source, source.replace("😀'", "😀']"))!
	shape := Shape.new(current.tree, [.field_declaration, .declaration_name])
	assert shape.texts[.field_declaration] == ["value string @[json: '😀']"]
	assert shape.texts[.declaration_name] == ['Item', 'value', 'next']
}

const grammar_source = '$if linux { fn platform() {} } ' +
	'$else { fn platform() {} }\n' +
	'struct Item[T] {\n@[required]\nvalue T\n}\n' +
	'__global (\n@[weak]\ncount int\n)\n' +
	'fn borrow[^a, T](value &^a T) &^a T { return value }\n' +
	'fn work[T](value T) {\n' +
	' values := [..]int[1, 2]\n' +
	' item := Item[int]{value: values[0]}\n' +
	' table := {"😀" value}\n' +
	' callback := fn (int) {}\n' +
	' match value { []int {} fn (int) int {} else {} }\n' +
	' $for field in T.fields { emit(value.$(field.name)) }\n' +
	' rows := sql db { select from Item where id > count limit 8 }!\n' +
	' asm volatile amd64 { mov rax, value ; =r (count) }\n' +
	'}\nfn next() {}'

fn test_incremental_edit_repairs_combined_grammar_without_mutating_snapshot() {
	needle := '"😀"'
	offset := grammar_source.index(needle)? + needle.len
	at := Snapshot.new(grammar_source)!.position(offset, .utf16)!
	repair := Repair{at, ':', 3, none}
	expected_source := grammar_source.replace(needle, needle + repair.insert)
	current := repair.apply(grammar_source, expected_source)!
	expected := {
		syntax.Kind.comptime_if: 1
		.comptime_for:           1
		.comptime_member:        1
		.array_initializer:      1
		.map_expression:         1
		.map_entry:              1
		.bracket_application:    1
		.attribute_list:         2
		.lifetime:               3
		.sql_expression:         1
		.asm_expression:         1
		.asm_constraint:         1
	}
	shape := Shape.new(current.tree, [.function_declaration])
	for kind, count in expected {
		assert shape.kinds.filter(it == kind).len == count, kind.str()
	}
	functions := shape.texts[.function_declaration]
	assert functions.last() == 'fn next() {}'
}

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
	needle := 'sizeof[[]int'
	offset := runtime_source.index(needle)? + needle.len
	at := Snapshot.new(runtime_source)!.position(offset, .utf16)!
	repair := Repair{at, ']()', 1, Kind.right_bracket}
	expected_source := runtime_source.replace(needle, needle + repair.insert)
	current := repair.apply(runtime_source, expected_source)!
	expected := {
		syntax.Kind.implements_clause: 1
		.operator_name:                1
		.lambda_expression:            1
		.lock_expression:              1
		.lock_clause:                  2
		.send_expression:              1
		.select_expression:            1
		.select_branch:                2
		.launch_expression:            2
		.guard_bindings:               1
		.goto_statement:               1
		.argument:                     3
		.builtin_expression:           2
	}
	shape := Shape.new(current.tree, [.declaration_name])
	for kind, count in expected {
		assert shape.kinds.filter(it == kind).len == count, kind.str()
	}
	names := shape.texts[.declaration_name]
	assert names.last() == 'next'
}
