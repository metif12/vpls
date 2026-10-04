module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_handler_retains_receiver_and_block() {
	source := 'fetch() or { fallback() }'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.or_expression,
		.call_expression,
		.name,
		.block,
		.expression_statement,
		.expression_list,
		.call_expression,
		.name,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
	assert parsed.tree.root().text() == source
}

fn test_handler_without_receiver_keeps_a_missing_expression() {
	source := 'or { 0 }'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].code == .expected_expression
	expected := [
		Kind.or_expression,
		.missing,
		.block,
		.expression_statement,
		.expression_list,
		.literal,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
	file := 'fn work() { fetch(); or { fallback } }'
	broken := Parse.file(Lexed.new(file))!
	shape := Shape.new(broken.tree, [.or_expression])
	assert shape.texts[.or_expression] == ['or { fallback }']
}

fn test_handler_binds_to_binary_operand_and_inside_unary_operand() {
	sources := [
		'a + fetch() or { 0 } * b',
		'a && fetch() or { false }',
		'!fetch() or { false }',
		'-fetch() or { 0 }',
		'*fetch() or { fallback }',
		'a ** fetch() or { 1 } ** b',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		shape := Shape.new(parsed.tree, [.or_expression])
		handlers := shape.texts[.or_expression]
		assert handlers.len == 1
		assert handlers[0].starts_with('fetch() or'), source
	}
	binary := 'a + fetch() or { 0 } * b'
	tree := Parse.expression(Lexed.new(binary))!.tree
	shape := Shape.new(tree, [.binary_expression])
	assert shape.texts[.binary_expression] == [binary, 'fetch() or { 0 } * b']
	grouped := '(a + fetch()) or { 0 }'
	parsed := Parse.expression(Lexed.new(grouped))!
	mut children := parsed.tree.root().children()
	assert children.next()?.kind == .or_expression
}

fn test_address_receiver_completes_before_handler() {
	source := '&items[key] or { fallback }'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.or_expression,
		.prefix_expression,
		.index_expression,
		.name,
		.name,
		.block,
		.expression_statement,
		.expression_list,
		.name,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
	grouped := '&(items[key] or { fallback })'
	group := Parse.expression(Lexed.new(grouped))!
	assert group.diagnostics.len == 0
	mut children := group.tree.root().children()
	assert children.next()?.kind == .prefix_expression
	cast := '&value as &Item or { fallback }'
	cast_parse := Parse.expression(Lexed.new(cast))!
	assert cast_parse.diagnostics.len == 0
	shape := Shape.new(cast_parse.tree, [.prefix_expression])
	assert shape.texts[.prefix_expression] == ['&value as &Item']
}

fn test_handlers_compose_with_postfix_and_control_expressions() {
	sources := [
		'fetch() or { fallback }.field[0]',
		'fetch() or { fallback }(argument)',
		'first() or { second() or { third() } }',
		'first() or { second() } or { third() }',
		'consume(fetch() or { 0 }, other)',
		'items[key] or { fallback }',
		'items[lo..hi] or { fallback }',
		'unsafe { fetch() } or { fallback }',
		'if ready() or { false } { work() } else {}',
		'match fetch() or { 0 } { 0 {} else {} }',
		'if ready { fetch() } else { other() } or { fallback }',
		'match value { 0 { fetch() } else { other() } } or { fallback }',
		"'value: \${fetch() or { 0 }}'",
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_handler_newlines_preserve_attachment_and_statement_boundaries() {
	valid := [
		'x := fetch()\n or { 0 }\n consume(x)',
		'x := fetch()\r\n or\r\n { 0 }',
		'x := fetch() or { return }',
		'for { fetch() or { break }\n next() }',
		'for { fetch() or { continue }\n next() }',
		'assert fetch() or { false }, explain()',
		'for item in fetch() or { return } {}',
		'for i := fetch() or { 0 }; i < n; i++ {}',
		'&items[key]\n or { fallback }',
	]
	for statement in valid {
		source := 'fn work() { ${statement} }'
		assert Parse.file(Lexed.new(source))!.diagnostics.len == 0, statement
	}
	invalid := 'fn work() { fetch(); or { fallback } }'
	assert Parse.file(Lexed.new(invalid))!.diagnostics.len > 0
	source := 'fn work() { fetch() or { fallback }\n consume() }'
	parsed := Parse.file(Lexed.new(source))!
	shape := Shape.new(parsed.tree, [.or_expression])
	assert shape.texts[.or_expression] == ['fetch() or { fallback }']
}

fn test_handler_recovery_preserves_call_closer_and_later_function() {
	source := 'consume(fetch() or, other)'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].expected == .left_brace
	shape := Shape.new(parsed.tree, [.name])
	assert shape.texts[.name] == ['consume', 'fetch', 'other']
	prefixes := [
		'fetch() or',
		'fetch() or {',
		'fetch() or { nested(',
		'fetch() or { return',
	]
	for prefix in prefixes {
		source_file := 'fn broken() { ' + prefix + '\nfn next() {}'
		result := Parse.file(Lexed.new(source_file))!
		assert result.diagnostics.len > 0, prefix
		mut items := result.tree.root().children()
		assert items.next()?.kind == .function_declaration
		assert items.next()?.text() == 'fn next() {}', prefix
	}
}

fn test_deep_handler_chains_and_bodies_use_task_storage() {
	depth := 10000
	chain := 'value' + ' or { fallback }'.repeat(depth)
	assert Parse.expression(Lexed.new(chain))!.diagnostics.len == 0
	prefix := 'fetch() or { '.repeat(depth) + 'fallback'
	closed := prefix + '}'.repeat(depth)
	assert Parse.expression(Lexed.new(closed))!.diagnostics.len == 0
	assert Parse.expression(Lexed.new(prefix))!.diagnostics.len == depth
}
