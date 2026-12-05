module parser

import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_if_expression_has_ordered_conditions_and_blocks() {
	source := 'if ready { 1 } else if waiting { 2 } else { 3 }'
	parsed := EntryPoint.expression.source(source)!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.if_expression,
		.name,
		.block,
		.expression_statement,
		.expression_list,
		.literal,
		.if_expression,
		.name,
		.block,
		.expression_statement,
		.expression_list,
		.literal,
		.block,
		.expression_statement,
		.expression_list,
		.literal,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
	assert parsed.tree.root().text() == source
}

fn test_conditionals_compose_with_existing_expressions() {
	sources := [
		'if ready { value }',
		'if ready { value }\nelse { fallback }',
		'f(if ready { 1 } else { 2 }, other)',
		'(if ready { left } else { right }).value',
		'1 + if ready { 2 } else { 3 } * 4',
		"'value: \${if ready { 1 } else { 2 }}'",
		'if value := fetch() { consume(value) } else { fail() }',
	]
	for source in sources {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
	guard := 'if value := fetch() { value }'
	parsed := EntryPoint.expression.source(guard)!
	shape := Shape.new(parsed.tree, [.guard_expression])
	assert shape.texts[.guard_expression] == ['value := fetch()']
}

fn test_for_headers_have_distinct_structures() {
	cases := {
		'for node.kind in kinds {}':         Kind.condition_clause
		'for next() in kinds {}':            .condition_clause
		'for ok && state in kinds {}':       .condition_clause
		'for ready {}':                      .condition_clause
		'for (value in items) {}':           .condition_clause
		'for value !in items {}':            .condition_clause
		'for value in items {}':             .iterator_clause
		'for key, value in items {}':        .iterator_clause
		'for mut value in items {}':         .iterator_clause
		'for key, mut value in items {}':    .iterator_clause
		'for i in lo + 1 .. hi {}':          .iterator_clause
		'for i := 0; i < n; i++ {}':         .for_clause
		'for i = 0; i < n; i += 1 {}':       .for_clause
		'for a, b := pair(); a < b; a++ {}': .for_clause
		'for start(); ready; advance() {}':  .for_clause
		'for ;; {}':                         .for_clause
		'for ; ready; {}':                   .for_clause
		'for i := 0;; i++ {}':               .for_clause
	}
	header_kinds := [Kind.condition_clause, .iterator_clause, .for_clause]
	for header, expected in cases {
		source := 'fn run() { ${header} }'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len == 0, '${header}: ${parsed.diagnostics}'
		shape := Shape.new(parsed.tree, [])
		assert shape.kinds.filter(it in header_kinds) == [expected]
		assert parsed.tree.root().text() == source
	}
	forever := EntryPoint.file.source('fn run() { for {} }')!
	shape := Shape.new(forever.tree, [.for_statement])
	assert forever.diagnostics.len == 0
	assert shape.texts[.for_statement] == ['for {}']
	assert shape.kinds.filter(it in header_kinds).len == 0
}

fn test_for_initializer_and_update_reuse_assignment_nodes() {
	source := 'fn run() { for a, b := pair(); a < b; a, b = b, a {} }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.local_declaration, .assignment_statement])
	assert shape.texts[.local_declaration] == ['a, b := pair()']
	assert shape.texts[.assignment_statement] == ['a, b = b, a']
}

fn test_iterator_ranges_keep_both_bounds() {
	source := 'fn run() { for i in start + 1 .. finish - 1 { consume(i) } }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.range_expression])
	assert shape.texts[.range_expression] == ['start + 1 .. finish - 1']
	assert shape.kinds.filter(it == .binary_expression).len == 2
	invalid := 'fn run() { for i in 0 ... n {} }'
	broken := EntryPoint.file.source(invalid)!
	assert broken.diagnostics.len == 1
	assert broken.diagnostics[0].expected == .range
}

fn test_loop_labels_and_jump_statements() {
	source := 'fn run() { outer: for {\n' +
		' if ready { break outer }\n' +
		' for item in items { continue }\n' +
		' continue outer\n' +
		'} }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.break_statement, .continue_statement])
	assert shape.texts[.break_statement] == ['break outer']
	assert shape.texts[.continue_statement] == ['continue', 'continue outer']
	assert shape.kinds.filter(it == .labeled_statement).len == 1
}

fn test_jump_labels_do_not_consume_next_line_expression() {
	source := 'fn run() { for { break\n consume()\n continue\n consume() } }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.expression_statement])
	assert Kind.label_reference !in shape.kinds
	assert shape.texts[.expression_statement] == ['consume()', 'consume()']
}

fn test_control_headers_respect_line_boundaries() {
	valid := [
		'if ready\n {} else\n {}',
		'if value :=\n fetch() {}',
		'for item in\n values {}',
		'for i in 0 ..\n count {}',
		'for i := 0;\n i < count;\n i++\n {}',
	]
	for header in valid {
		source := 'fn run() { ${header} }'
		assert EntryPoint.file.source(source)!.diagnostics.len == 0, header
	}
	invalid := [
		'if value\n := fetch() {}',
		'for item\n in values {}',
		'for i in 0\n .. count {}',
	]
	for header in invalid {
		source := 'fn run() { ${header} }'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len > 0, header
		assert parsed.tree.root().text() == source
	}
}

fn test_missing_delimiters_preserve_else_branch() {
	prefixes := [
		'if ready',
		'if ready { work()',
		'if ready { work(',
		'if ready { value :=',
		'if ready { value is Box[',
		'if ready { for item in items { work()',
	]
	for prefix in prefixes {
		source := prefix + '\nelse { fallback() }'
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len > 0, prefix
		shape := Shape.new(parsed.tree, [.block])
		blocks := shape.texts[.block]
		assert blocks.last() == '{ fallback() }', prefix
		assert parsed.tree.root().text() == source
	}
}

fn test_unfinished_control_flow_preserves_following_function() {
	prefixes := [
		'if',
		'if ready {',
		'if value :=',
		'if ready {} else',
		'for',
		'for i in',
		'for i in 0 ..',
		'for i := 0;',
		'for i := 0; i <',
		'for i := 0; i < n; i +=',
		'for { outer:',
	]
	for prefix in prefixes {
		source := 'fn broken() { ' + prefix + '\nfn next() {}'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len > 0, prefix
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == .function_declaration
		assert items.next()?.text() == 'fn next() {}', prefix
		assert parsed.tree.root().text() == source
	}
}

fn test_deep_control_flow_uses_task_storage() {
	depth := 10000
	for head in ['if ready {', 'if ready{'] {
		conditional := head.repeat(depth) + '1' + '}'.repeat(depth)
		assert EntryPoint.expression.source(conditional)!.diagnostics.len == 0
	}
	chain := 'if ready {} else '.repeat(depth) + '{}'
	assert EntryPoint.expression.source(chain)!.diagnostics.len == 0
	loops := 'fn run() {' + 'for {'.repeat(depth) + 'break' +
		'}'.repeat(depth + 1)
	assert EntryPoint.file.source(loops)!.diagnostics.len == 0
	missing := 'if ready {'.repeat(depth) + '1'
	assert EntryPoint.expression.source(missing)!.diagnostics.len == depth
}

fn test_multi_binding_and_mutable_guards_preserve_binding_order() {
	sources := [
		'if a, b := fetch() { consume(a, b) }',
		'if mut a, mut b := fetch() { consume(a, b) } else {}',
		'if mut value := fetch() { consume(value) }',
		'if a,\n b :=\n fetch() {}',
	]
	for source in sources {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
		shape := Shape.new(parsed.tree, [.guard_expression])
		assert shape.kinds.filter(it == .guard_expression).len == 1
	}
	source := 'if mut a, b := fetch() {}'
	parsed := EntryPoint.expression.source(source)!
	shape := Shape.new(parsed.tree, [.guard_bindings, .guard_binding])
	assert shape.texts[.guard_bindings] == ['mut a, b']
	assert shape.texts[.guard_binding] == ['mut a']
	for invalid in ['if a, b {}', 'if mut a {}', 'if a, := fetch() {}'] {
		assert EntryPoint.expression.source(invalid)!.diagnostics.len > 0
	}
}
