module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_global_group_retains_types_initializers_and_qualifiers() {
	source := 'pub __global (\n count int\n total = 1 + 2\n' +
		' volatile C.flag u32 = 0\n)'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.global_declaration,
		.global_list,
		.global_binding,
		.declaration_name,
		.named_type,
		.global_binding,
		.declaration_name,
		.binary_expression,
		.literal,
		.literal,
		.global_binding,
		.declaration_name,
		.named_type,
		.literal,
	]
	shape := Shape.new(parsed.tree, [.declaration_name, .global_binding])
	assert shape.kinds == expected
	assert shape.texts[.declaration_name] == ['count', 'total', 'C.flag']
	bindings := ['count int', 'total = 1 + 2', 'volatile C.flag u32 = 0']
	assert shape.texts[.global_binding] == bindings
	assert parsed.tree.root().text() == source
}

fn test_global_single_and_grouped_forms_share_binding_grammar() {
	bindings := [
		'value = 1',
		'count int',
		'count int = 1',
		'C.errno int',
		'JS.value &Item',
		'pub count int',
		'pub mut count int = 1',
		'const limit = 64',
		'volatile status u32',
		'pub mut const volatile status u32 = 0',
		'shared shared State',
		'pub shared shared State',
		'pub atomic atomic int',
		'pointer ?&Item',
		'buffer [count + 1]u8',
		'lookup map[string][]?int',
		'events chan int',
		'callback fn (int) !int',
		'callback = fn (value int) int { return value }',
		'callback fn (int) int = fn (value int) int { return value }',
	]
	for binding in bindings {
		for source in ['__global ${binding}', '__global (${binding})'] {
			parsed := Parse.file(Lexed.new(source))!
			assert parsed.diagnostics.len == 0, source
			shape := Shape.new(parsed.tree, [.global_binding])
			assert shape.texts[.global_binding] == [binding], source
		}
	}
}

fn test_global_initializers_use_existing_expression_grammar() {
	values := [
		'fetch() or { fallback }',
		'if ready { 1 } else { 2 }',
		'match mode { 0 { 1 } else { 2 } }',
		'unsafe { load() }',
		'fn [base] (value int) int { return value + base }',
		'fn () int { return 1 }()',
		"'中\${value}'",
	]
	for value in values {
		source := '__global (\n current = ${value}\n next int\n)\nfn run() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, value
		shape := Shape.new(parsed.tree, [.declaration_name])
		assert shape.texts[.declaration_name] == ['current', 'next', 'run']
	}
}

fn test_global_separators_and_required_operands_respect_line_boundaries() {
	expected := ['a', 'b', 'c', 'd', 'e', 'next']
	for ending in ['\n', '\r\n', '\r'] {
		source := '__global (\n a =\n 1 +\n 2\n b int; c = 3;\n);\n' +
			'__global d int\n__global e = 4;\nfn next() {}'
		parsed := Parse.file(Lexed.new(source.replace('\n', ending)))!
		assert parsed.diagnostics.len == 0
		shape := Shape.new(parsed.tree, [.declaration_name])
		assert shape.texts[.declaration_name] == expected
	}
	for source in ['__global ()', '__global (;)', '__global (\n)'] {
		assert Parse.file(Lexed.new(source))!.diagnostics.len == 0
	}
	source := '__global (a int b int)'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].expected == .semicolon
	shape := Shape.new(parsed.tree, [.declaration_name])
	assert shape.texts[.declaration_name] == ['a', 'b']
}

fn test_missing_global_type_does_not_consume_next_binding() {
	source := '__global (\n broken\n next int\n)'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].code == .expected_type
	shape := Shape.new(parsed.tree, [.declaration_name, .named_type])
	assert shape.texts[.declaration_name] == ['broken', 'next']
	assert shape.texts[.named_type] == ['int']
	assert shape.kinds.filter(it == .missing).len == 1
}

fn test_unfinished_globals_preserve_following_declarations() {
	prefixes := [
		'__global',
		'__global missing',
		'__global value =',
		'__global value = fetch(',
		'__global (',
		'__global (value int',
		'__global (value map[string',
		'__global (pub mut',
	]
	for prefix in prefixes {
		for next in ['fn next() {}', 'pub fn next() {}', 'struct Next {}'] {
			source := prefix + '\n' + next
			parsed := Parse.file(Lexed.new(source))!
			assert parsed.diagnostics.len > 0, source
			mut items := parsed.tree.root().children()
			assert items.next()?.kind == .global_declaration
			assert items.next()?.text() == next, source
		}
	}
	for next in ['fn next() {}', 'pub fn next() {}'] {
		source := '__global (value = fn () {\n' + next
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == .global_declaration
		assert items.next()?.text() == next
	}
	source := '__global (\npub\nfn next() {}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	mut items := parsed.tree.root().children()
	assert items.next()?.kind == .global_declaration
	assert items.next()?.text() == 'pub\nfn next() {}'
}

fn test_invalid_global_items_make_progress_and_keep_later_bindings() {
	fragments := ['42;', ',;', ':;', '=;', 'broken =;', 'mut;', 'C. = 1;']
	for fragment in fragments {
		source := '__global (${fragment}\n next int)\nfn run() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, fragment
		shape := Shape.new(parsed.tree, [.declaration_name])
		names := shape.texts[.declaration_name]
		assert names[names.len - 2..] == ['next', 'run'], fragment
		assert parsed.tree.root().text() == source
	}
}

fn test_global_group_and_nested_initializer_use_task_storage() {
	count := 10000
	source := '__global (\n' + 'value int\n'.repeat(count) + ')'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it == .global_binding).len == count
	prefix := '__global callback = ' + 'fn () { return '.repeat(count) + '0'
	closed := prefix + '}'.repeat(count)
	assert Parse.file(Lexed.new(closed))!.diagnostics.len == 0
	assert Parse.file(Lexed.new(prefix))!.diagnostics.len == count
}
