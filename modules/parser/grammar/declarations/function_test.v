module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_function_expression_retains_signature_bindings_and_body() {
	source := 'fn [base, mut total] (value int) int { return value + base }'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.function_expression,
		.closure_bindings,
		.closure_binding,
		.closure_binding,
		.declaration_parameters,
		.parameter,
		.parameter_name,
		.named_type,
		.named_type,
		.block,
		.return_statement,
		.expression_list,
		.binary_expression,
		.name,
		.name,
	]
	shape := Shape.new(parsed.tree, [.closure_binding, .parameter_name])
	assert shape.kinds == expected
	assert shape.texts[.closure_binding] == ['base', 'mut total']
	assert shape.texts[.parameter_name] == ['value']
	assert parsed.tree.root().text() == source
}

fn test_function_expression_reuses_parameters_and_return_types() {
	sources := [
		'fn () {}',
		'fn [] () {}',
		'fn (left, right int) int { return left + right }',
		'fn (mut values []int, rest ...int) {}',
		'fn (callback fn (int) !int) !int { return callback(1)! }',
		'fn () ?int { return none }',
		'fn () !(int, string) { return 1, "ok" }',
		'fn () fn () int { return fn () int { return 1 } }',
		'fn [value,] () { consume(value) }',
		'fn [T] (value T) T { return value }',
		'fn [base] [T] (value T) T { return value }',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_closure_binding_modifiers_and_generic_list_keep_source_structure() {
	source := 'fn [mut a, shared b, atomic c, mut shared d, shared]' +
		' [T, U] (value T) U { return convert(value) }'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.closure_binding, .generic_parameters])
	expected := ['mut a', 'shared b', 'atomic c', 'mut shared d', 'shared']
	assert shape.texts[.closure_binding] == expected
	assert shape.texts[.generic_parameters] == ['[T, U]']
	for name in ['value', 'T'] {
		text := 'fn [${name}] () {}'
		result := Parse.expression(Lexed.new(text))!
		assert result.diagnostics.len == 0
		assert Shape.new(result.tree, []).kinds.contains(.closure_binding)
	}
}

fn test_function_expressions_compose_with_operators_and_control_flow() {
	sources := [
		'fn (x int) int { return x }(1)',
		'(fn () int { return 1 })()',
		'consume(fn [value] () { emit(value) }, other)',
		'fn () !int { return fetch()! }() or { 0 }',
		'if ready { fn () {} } else { fn () {} }',
		'match value { 0 { fn () {} } else { fn () {} } }',
		'!fn () bool { return true }()',
		"'value: \${fn () int { return 1 }()}'",
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
	source := 'fn () int { return 1 }() + 2'
	parsed := Parse.expression(Lexed.new(source))!
	shape := Shape.new(parsed.tree, [.call_expression, .function_expression])
	assert shape.kinds[0] == .binary_expression
	assert shape.texts[.call_expression] == ['fn () int { return 1 }()']
	assert shape.texts[.function_expression] == ['fn () int { return 1 }']
}

fn test_closure_lists_and_bodies_accept_all_line_endings() {
	for ending in ['\n', '\r\n', '\r'] {
		source := 'fn work() {\n callback := fn [\n value,\n mut total,\n' +
			'] (item int) int\n { return item }\n callback(value)\n}'
		text := source.replace('\n', ending)
		parsed := Parse.file(Lexed.new(text))!
		assert parsed.diagnostics.len == 0
		shape := Shape.new(parsed.tree, [.closure_binding])
		assert shape.texts[.closure_binding] == ['value', 'mut total']
		assert shape.kinds.filter(it == .local_declaration).len == 1
		assert shape.kinds.filter(it == .function_expression).len == 1
	}
}

fn test_closure_recovery_preserves_signature_and_outer_delimiters() {
	sources := [
		'fn [value () {}',
		'fn [mut] () {}',
		'fn [value other] () {}',
		'fn [1, value] () {}',
		'fn [value] (item int {}',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, source
		shape := Shape.new(parsed.tree, [])
		assert shape.kinds.contains(.declaration_parameters), source
		assert shape.kinds.contains(.block), source
	}
	source := 'consume(fn [value] (), other)'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].expected == .left_brace
	shape := Shape.new(parsed.tree, [.name])
	assert shape.texts[.name] == ['consume', 'other']
}

fn test_unfinished_closures_preserve_following_declarations() {
	prefixes := [
		'fn',
		'fn [',
		'fn [mut',
		'fn [value',
		'fn [value] [T',
		'fn [value] (',
		'fn [value] (item',
		'fn [value] (item int)',
		'fn [value] () { consume(',
	]
	for prefix in prefixes {
		source := 'fn broken() { callback := ' + prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == .function_declaration
		assert items.next()?.text() == 'fn next() {}', prefix
	}
}

fn test_deep_function_expressions_use_task_storage() {
	depth := 10000
	prefix := 'fn [value] () { return '.repeat(depth) + 'value'
	closed := prefix + '}'.repeat(depth)
	parsed := Parse.expression(Lexed.new(closed))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it == .function_expression).len == depth
	assert Parse.expression(Lexed.new(prefix))!.diagnostics.len == depth
}

fn test_long_capture_list_keeps_individual_bindings() {
	count := 10000
	source := 'fn [' + 'value,'.repeat(count) + '] () {}'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it == .closure_binding).len == count
}

fn test_operator_method_names_preserve_tokens() {
	operators := [
		'+',
		'-',
		'*',
		'/',
		'%',
		'**',
		'==',
		'!=',
		'<',
		'<=',
		'>',
		'>=',
		'|',
		'^',
		'[]',
		'[]=',
	]
	for operator in operators {
		signature := 'fn (value Item) ${operator} (other Item) Item'
		source := signature + ' { return value }'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, operator
		shape := Shape.new(parsed.tree, [.operator_name])
		assert shape.texts[.operator_name] == [operator]
		assert shape.kinds.contains(.receiver)
	}
	for source in ['fn +(value int) {}', 'fn (a Item) +=(b Item) {}'] {
		assert Parse.file(Lexed.new(source))!.diagnostics.len > 0
	}
}

fn test_anonymous_parameters_accept_nested_types() {
	sources := [
		'fn (int, []string, fn (int) int) {}',
		'fn (shared values []int, value T) {}',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, '${source}: ${parsed.diagnostics}'
	}
}
