module parser

import modules.lexer { Lexed }
import modules.testkit.syntaxshape { Shape }

fn test_modified_and_spread_call_arguments() {
	source := 'call(mut buffer, shared state, ...items, value)'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.argument])
	assert shape.texts[.argument] == ['mut buffer', 'shared state', '...items']
	assert Parse.expression(Lexed.new('call(shared)'))!.diagnostics.len == 0
	for invalid in ['call(mut)', 'call(..., next)', 'call(shared value, ...)'] {
		assert Parse.expression(Lexed.new(invalid))!.diagnostics.len > 0
	}
}

fn test_member_chains_cross_lines_without_crossing_explicit_semicolons() {
	for ending in ['\n', '\r\n', '\r'] {
		source := 'fn work() { x := create()\n .first(mut value)\n .last()\n' +
			' next()\n }'
		parsed := Parse.file(Lexed.new(source.replace('\n', ending)))!
		assert parsed.diagnostics.len == 0
		shape := Shape.new(parsed.tree, [])
		assert shape.kinds.filter(it == .call_expression).len == 4
		assert shape.kinds.filter(it == .local_declaration).len == 1
	}
	source := 'fn work() { create();\n .first }'
	parsed := Parse.file(Lexed.new(source))!
	shape := Shape.new(parsed.tree, [.member_expression])
	assert shape.texts[.member_expression] == ['.first']
	assert Parse.expression(Lexed.new('+value * 2'))!.diagnostics.len == 0
	split := Parse.file(Lexed.new('fn work() { a\n + b }'))!
	statements := Shape.new(split.tree, [.expression_statement])
	assert statements.texts[.expression_statement] == ['a', '+ b']
}
