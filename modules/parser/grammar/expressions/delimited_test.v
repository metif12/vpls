module parser

import modules.testkit.syntax { Shape }

fn test_modified_and_spread_call_arguments() {
	source := 'call(mut buffer, shared state, ...items, value)'
	parsed := EntryPoint.expression.source(source)!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.argument])
	assert shape.texts[.argument] == ['mut buffer', 'shared state', '...items']
	assert EntryPoint.expression.source('call(shared)')!.diagnostics.len == 0
	for invalid in ['call(mut)', 'call(..., next)', 'call(shared value, ...)'] {
		assert EntryPoint.expression.source(invalid)!.diagnostics.len > 0
	}
}

fn test_member_chains_cross_lines_without_crossing_explicit_semicolons() {
	for ending in ['\n', '\r\n', '\r'] {
		source := 'fn work() { x := create()\n .first(mut value)\n .last()\n' +
			' next()\n }'
		parsed := EntryPoint.file.source(source.replace('\n', ending))!
		assert parsed.diagnostics.len == 0
		shape := Shape.new(parsed.tree, [])
		assert shape.kinds.filter(it == .call_expression).len == 4
		assert shape.kinds.filter(it == .local_declaration).len == 1
	}
	source := 'fn work() { create();\n .first }'
	parsed := EntryPoint.file.source(source)!
	shape := Shape.new(parsed.tree, [.member_expression])
	assert shape.texts[.member_expression] == ['.first']
	assert EntryPoint.expression.source('+value * 2')!.diagnostics.len == 0
	split := EntryPoint.file.source('fn work() { a\n + b }')!
	statements := Shape.new(split.tree, [.expression_statement])
	assert statements.texts[.expression_statement] == ['a', '+ b']
}
