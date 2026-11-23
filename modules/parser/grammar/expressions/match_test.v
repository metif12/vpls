module parser

import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_match_patterns_accept_types_and_values() {
	sources := [
		'match value { []int {} map[string]int {} fn (int) int {} else {} }',
		'match value { Value {} &Item {} else {} }',
		'match [1, 2]! { [1, 2]! {} else {} }',
	]
	for source in sources {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, '${source}: ${parsed.diagnostics}'
	}
}

fn test_match_preserves_subject_patterns_and_branch_blocks() {
	expected := [
		Kind.match_expression,
		.name,
		.match_body,
		.match_branch,
		.match_patterns,
		.match_pattern,
		.member_expression,
		.match_pattern,
		.member_expression,
		.block,
		.expression_statement,
		.expression_list,
		.literal,
		.match_branch,
		.block,
		.expression_statement,
		.expression_list,
		.literal,
	]
	for subject in ['value', 'mut value'] {
		source := 'match ${subject} { .red, .blue { 1 } else { 2 } }'
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0
		shape := Shape.new(parsed.tree, [.match_pattern])
		assert shape.kinds == expected
		assert shape.texts[.match_pattern] == ['.red', '.blue']
		assert parsed.tree.root().text() == source
	}
}

fn test_match_expressions_compose_with_existing_grammar() {
	sources := [
		'match value {}',
		'match value { int { value } string { value.len } }',
		'match value { pkg.Type { value } else {} }',
		'match value { -1, 0 { false } else { true } }',
		"match value { 'one' { 1 } 'two' { 2 } else { 0 } }",
		'match value { Color.red { 1 } limits.high + 1 { 2 } }',
		'match f(x[0]) { 0 { 1 } else { 2 } }',
		'f(match x { 0 { 1 } else { 2 } }, y)',
		'(match x { 0 { left } else { right } }).value',
		'1 + match x { 0 { 2 } else { 3 } } * 4',
		"'value: \${match x { 0 { 1 } else { 2 } }}'",
		'match x { 0 { if ready { 1 } else { 2 } } else { 3 } }',
	]
	for source in sources {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_match_ranges_are_inclusive_and_keep_bound_expressions() {
	source := 'match value { low + 1 ... high - 1, 100 { true } else {} }'
	parsed := EntryPoint.expression.source(source)!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.match_pattern, .range_expression])
	expected := ['low + 1 ... high - 1', '100']
	assert shape.texts[.match_pattern] == expected
	assert shape.texts[.range_expression] == expected[..1]
	invalid := 'match value { 0 .. 10 {} else {} }'
	broken := EntryPoint.expression.source(invalid)!
	assert broken.diagnostics.len == 1
	assert broken.diagnostics[0].expected == .ellipsis
	assert broken.tree.root().text() == invalid
}

fn test_match_patterns_and_bodies_have_separate_line_boundaries() {
	sources := [
		'match value\n { .red,\n .blue\n { 1 }\n else\n { 2 } }',
		'match value { 0 ...\n 10 {}\n 20 {} }',
		'match value { 0 { return\n 1 }\r else {} }',
		'match value { 0 {}\r\n 1 {}; else {} }',
	]
	for source in sources {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
	}
	invalid := [
		'match value { 0\n , 1 {} }',
		'match value { 0\n ... 10 {} }',
		'match value { 0, {} }',
	]
	for source in invalid {
		assert EntryPoint.expression.source(source)!.diagnostics.len > 0, source
	}
}

fn test_match_recovery_preserves_default_branch_and_call_closer() {
	prefixes := [
		'match value { 0',
		'match value { 0 ...',
		'match value { 0 { emit()',
		'match value { 0 { emit(',
		'match value { 0 { result :=',
		'match value { 0 { result is Box[',
	]
	for prefix in prefixes {
		source := prefix + '\nelse { fallback() } }'
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len > 0, prefix
		shape := Shape.new(parsed.tree, [.match_branch])
		branches := shape.texts[.match_branch]
		assert branches.last() == 'else { fallback() }', prefix
		assert parsed.tree.root().text() == source
	}
	source := 'consume(match value { 0 { 1 })'
	parsed := EntryPoint.expression.source(source)!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].expected == .right_brace
	mut children := parsed.tree.root().children()
	assert children.next()?.kind == .call_expression
	assert parsed.tree.root().text() == source
}

fn test_match_recovery_preserves_following_function() {
	prefixes := [
		'match',
		'match value',
		'match value {',
		'match value { .red,',
		'match value { 1 ...',
		'match value { 1 { consume(',
		'match value { else',
	]
	for prefix in prefixes {
		source := 'fn broken() { return ' + prefix + '\nfn next() {}'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len > 0, prefix
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == .function_declaration
		assert items.next()?.text() == 'fn next() {}', prefix
	}
}

fn test_unexpected_pattern_tokens_make_progress() {
	sources := [
		'match value { , : .. {} else {} }',
		'match value {\n ,\n :\n ..\n {} }',
		'match value { else else else }',
		'match value { ,,,, }',
		'match value { 1, 2, }',
		'match value { 1 { ) ] , : .. } else {} }',
		'match value { ) ] }',
	]
	for source in sources {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len > 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_deep_matches_and_missing_closers_use_task_storage() {
	depth := 10000
	prefix := 'match value { 0 { '.repeat(depth) + '1'
	closed := EntryPoint.expression.source(prefix + '} }'.repeat(depth))!
	assert closed.diagnostics.len == 0
	open := EntryPoint.expression.source(prefix)!
	assert open.diagnostics.len == depth * 2
	assert open.tree.root().end == prefix.len
}
