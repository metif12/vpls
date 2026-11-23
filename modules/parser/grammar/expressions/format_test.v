module parser

import modules.testkit.syntax { Shape }

fn test_interpolation_format_components_and_dynamic_expressions() {
	formats := [
		'08.2f',
		'-10s',
		'0-+8.2f',
		'+0-(width)d',
		'+(width)d',
		'0(width)d',
		'(width).(precision)f',
		'_',
		'(width(")"))d',
		'(width("\${name}"))d',
	]
	for format in formats {
		source := "'\${value:" + format + "}'"
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
	}
	source := "'\${value:(width + 1).(precision)f}'"
	parsed := EntryPoint.expression.source(source)!
	shape := Shape.new(parsed.tree, [.group_expression])
	assert shape.texts[.group_expression] == ['(width + 1)', '(precision)']
}

fn test_malformed_interpolation_formats_produce_diagnostics() {
	for format in ['', '--8d', '4.2.1f', 'word', '()', '(width +)', '8.'] {
		source := "'\${value:" + format + "}'"
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len > 0, source
		assert parsed.tree.root().text() == source
	}
}
