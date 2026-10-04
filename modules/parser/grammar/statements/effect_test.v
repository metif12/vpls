module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_defer_modes_preserve_blocks_and_statement_order() {
	source := 'fn work() {\n' +
		' defer { release() }\n' +
		' defer(fn) { finish() }\n' +
		' consume()\n' +
		'}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.defer_statement, .defer_mode])
	expected := ['defer { release() }', 'defer(fn) { finish() }']
	assert shape.texts[.defer_statement] == expected
	assert shape.texts[.defer_mode] == ['(fn)']
	assert parsed.tree.root().text() == source
}

fn test_assert_condition_and_message_are_distinct_children() {
	source := 'fn work() { assert ready, explain(value) }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.function_declaration,
		.declaration_name,
		.declaration_parameters,
		.block,
		.assert_statement,
		.name,
		.call_expression,
		.name,
		.name,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
	assert parsed.tree.root().text() == source
}

fn test_assert_forms_and_line_boundaries() {
	valid := [
		'assert ready',
		"assert a == b, 'values differ'",
		"assert ready,\n 'message'",
		"assert ready, 'value: \${value}'",
		'assert compare(a, b)\n consume()',
		'assert (a\n == b); consume()',
		'assert if ready { true } else { false }',
		'assert match value { 0 { false } else { true } }',
	]
	for statement in valid {
		source := 'fn work() { ${statement} }'
		assert Parse.file(Lexed.new(source))!.diagnostics.len == 0, statement
	}
	invalid := [
		'assert',
		"assert , 'message'",
		'assert ready,',
		"assert ready, 'one', 'two'",
		"assert ready\n , 'message'",
		"assert ready 'message'",
	]
	for statement in invalid {
		source := 'fn work() { ${statement} }'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, statement
		assert parsed.tree.root().text() == source
	}
}

fn test_unsafe_block_is_an_expression_with_a_distinct_node() {
	source := 'unsafe { value }'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.unsafe_expression,
		.block,
		.expression_statement,
		.expression_list,
		.name,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
	sources := [
		'unsafe {}',
		'unsafe\n { value }',
		'unsafe { object }.field',
		'consume(unsafe { value }, other)',
		'1 + unsafe { value } * 2',
		'!unsafe { ready }',
		'if unsafe { ready } { work() } else {}',
		'match unsafe { value } { 0 {} else {} }',
		"'value: \${unsafe { value }}'",
	]
	for input in sources {
		assert Parse.expression(Lexed.new(input))!.diagnostics.len == 0, input
	}
}

fn test_defer_mode_diagnostics_preserve_the_body() {
	cases := {
		'defer() { release() }':      1
		'defer(local) { release() }': 1
		'defer(fn { release() }':     1
		'defer':                      1
	}
	for statement, count in cases {
		source := 'fn work() { ${statement} }'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == count, statement
		assert parsed.tree.root().text() == source
	}
	source := 'fn work() { defer(fn);\n { release() } }'
	assert Parse.file(Lexed.new(source))!.diagnostics.len == 0
}

fn test_effect_recovery_preserves_following_function() {
	prefixes := [
		'defer',
		'defer(',
		'defer(fn',
		'defer { release(',
		'assert',
		'assert ready,',
		'unsafe',
		'unsafe { consume(',
	]
	for prefix in prefixes {
		source := 'fn broken() { ' + prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == .function_declaration
		assert items.next()?.text() == 'fn next() {}', prefix
		assert parsed.tree.root().text() == source
	}
}

fn test_unfinished_effects_preserve_else_branch() {
	prefixes := [
		'defer { release(',
		'defer(fn',
		'assert ready,',
		'unsafe { consume(',
	]
	for prefix in prefixes {
		source := 'if ready { ' + prefix + '\nelse { fallback() }'
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		shape := Shape.new(parsed.tree, [.block])
		blocks := shape.texts[.block]
		assert blocks.last() == '{ fallback() }', prefix
	}
}

fn test_deep_effect_blocks_use_task_storage() {
	depth := 10000
	unsafe_prefix := 'unsafe { '.repeat(depth) + 'value'
	closed := unsafe_prefix + '}'.repeat(depth)
	assert Parse.expression(Lexed.new(closed))!.diagnostics.len == 0
	assert Parse.expression(Lexed.new(unsafe_prefix))!.diagnostics.len == depth
	deferred := 'fn work() { ' + 'defer { '.repeat(depth) + 'release()'
	complete := deferred + '}'.repeat(depth + 1)
	assert Parse.file(Lexed.new(complete))!.diagnostics.len == 0
	assert Parse.file(Lexed.new(deferred))!.diagnostics.len == depth + 1
}
