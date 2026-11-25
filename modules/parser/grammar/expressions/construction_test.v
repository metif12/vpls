module parser

import modules.lexer { Lexed }
import modules.testkit.syntax { Shape, SyntaxModel }

fn test_container_literals_and_conversions() {
	sources := [
		'[]',
		'[1, 2, 3]',
		'[[1, 2], [3, 4]]',
		'[1, 2]!',
		'[1, 2][0]',
		'[]int{len: 8, cap: 16, init: index * 2}',
		'[][][]int{len: n, init: [][]int{}}',
		'[4]int{init: index}',
		'[..]u32[1, 2]',
		'[..][..]int[[1, 2], [3, 4]]',
		'[2]Box[int]{init: Box[int]{value: 1}}',
		'[2]Box[int][Box[int]{}, Box[int]{}]',
		'[]Box[int](values)',
		'map[string][]int{"a": [1], "b": [2]}',
		'{"a": 1\n"b": 2}',
		'{.first: 1\n.second: 2}',
		'chan &Item{cap: size}',
		'?[]int(none)',
		'!Item(value)',
		'items[i, j]',
		'items[[1].first()]',
		'items#[..end]',
	]
	for source in sources {
		input := Lexed.new(source)
		parsed := EntryPoint.expression.parse(input)!
		model := SyntaxModel{ input: input, entry: .expression }
		model.verify(parsed)
		assert parsed.diagnostics.len == 0, '${source}: ${parsed.diagnostics}'
	}
}

fn test_struct_values_and_short_arguments_preserve_fields() {
	sources := [
		'Item{value: 1 other: 2}',
		'Item{...base, value: 2}',
		'Item{1, "x"}',
		'struct { value: 1, nested: struct { name: "x" } }',
		'configure(width: 1\nheight: 2\ntype: .normal)',
	]
	for source in sources {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
	}
	source := 'Item{...base, value: [1, 2], nested: Other{flag: true}}'
	parsed := EntryPoint.expression.source(source)!
	shape := Shape.new(parsed.tree, [.field_initializer, .update_expression])
	expected := ['value: [1, 2]', 'nested: Other{flag: true}', 'flag: true']
	assert shape.texts[.field_initializer] == expected
	assert shape.texts[.update_expression] == ['...base']
	assert shape.kinds.filter(it == .array_literal).len == 1
}

fn test_constructor_and_control_head_boundaries() {
	headers := [
		'if ready',
		'if ready && !stopped',
		'if key in [.first, .second] && !stopped',
		'if value == Item{}',
		'if Item{value: 1}.ready',
		'if mut item is Item',
		'for item in [Item{}, Item{}]',
		'for item in [1, 2]!',
		'for i in 0 .. limit',
		'for i := 0; i < limit; i++',
		'lock shared_state',
	]
	for header in headers {
		source := 'fn main() { ${header} {} }'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len == 0, '${header}: ${parsed.diagnostics}'
	}
}

fn test_control_heads_distinguish_positional_values_from_blocks() {
	nested := 'Box[Pair]{Pair{a, b}}'
	cases := {
		'if value != Pair{a, b} {}':         ['Pair{a, b}']
		'if ${nested}.ready {}':             [nested, 'Pair{a, b}']
		'if Box{a} !in items {}':            ['Box{a}']
		'if Box{a}[0] == b {}':              ['Box{a}']
		'if v != Empty{}\n && ready {}':     ['Empty{}']
		'match x{.a{v} .b{w}}':              []string{}
		'match x { (Box{v}) { w } }':        ['Box{v}']
		'call(if ready { v })':              []string{}
		'match x { .a { v }\n .b { w } }':   []string{}
		'if rlock state { state.ready } {}': []string{}
	}
	for source, expected in cases {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
		shape := Shape.new(parsed.tree, [.struct_expression])
		assert shape.texts[.struct_expression] == expected, source
	}
}

fn test_bracket_application_keeps_syntactic_ambiguity() {
	for source in ['f[T](x)', 'callbacks[index](x)', 'Box[T]{value: x}'] {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0
		shape := Shape.new(parsed.tree, [])
		assert shape.kinds.contains(.bracket_application)
	}
	types := ['f[[]int](x)', 'f[fn (int) !int](x)', 'f[map[int]string](x)']
	for source in types {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
	}
}

fn test_container_recovery_and_deep_nesting() {
	for prefix in ['[1,', 'Item{value:', 'map[string]int{', '[..]int['] {
		source := 'fn broken() { ${prefix}\nfn next() {}'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len > 0
		shape := Shape.new(parsed.tree, [.function_declaration])
		functions := shape.texts[.function_declaration]
		assert functions.last() == 'fn next() {}'
	}
	depth := 10000
	source := 'Item{value: '.repeat(depth) + '0' + '}'.repeat(depth)
	assert EntryPoint.expression.source(source)!.diagnostics.len == 0
	arrays := '['.repeat(depth) + '0' + ']'.repeat(depth)
	assert EntryPoint.expression.source(arrays)!.diagnostics.len == 0
}
