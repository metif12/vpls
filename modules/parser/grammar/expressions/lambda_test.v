module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_lambda_parameters_and_expression_body() {
	source := '|mut value, index| value + index'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.lambda_expression,
		.lambda_parameters,
		.lambda_parameter,
		.lambda_parameter,
		.binary_expression,
		.name,
		.name,
	]
	shape := Shape.new(parsed.tree, [.lambda_parameter])
	assert shape.kinds == expected
	assert shape.texts[.lambda_parameter] == ['mut value', 'index']
}

fn test_lambdas_compose_with_blocks_calls_and_other_expressions() {
	sources := [
		'|| 1',
		'|| { return 1 }',
		'|value| { return value }',
		'call(|x| x + 1, || 2)',
		'(|x| x + 1)(2)',
		'|x| |y| x + y',
		'|x| if x > 0 { x } else { 0 }',
		'false || ready()',
		'value | other',
	]
	for source in sources {
		assert Parse.expression(Lexed.new(source))!.diagnostics.len == 0, source
	}
}

fn test_lambda_recovery_and_deep_nesting() {
	for prefix in ['|', '|mut', '|value', '|value|', '|value| {'] {
		source := 'fn broken() { f := ' + prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		mut children := parsed.tree.root().children()
		assert children.next()?.kind == .function_declaration
		assert children.next()?.text() == 'fn next() {}', prefix
	}
	source := '|value| '.repeat(10000) + 'value'
	assert Parse.expression(Lexed.new(source))!.diagnostics.len == 0
}
