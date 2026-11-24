module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }

fn test_repository_grammar_keeps_constraints_and_member_roles() {
	source := 'fn choose[T Numeric, U pkg.Named](value T) U {}\n' +
		'interface Samples {\n data [4]f32\n call[T](value T) T\n}\n' +
		'struct Pair {\n Duo[int, string]\n label string\n}'
	model := SyntaxModel{ input: Lexed.new(source), entry: .file }
	parsed := model.check()!
	assert parsed.diagnostics.len == 0
	expected := {
		Kind.generic_parameter: ['T Numeric', 'U pkg.Named', 'T']
		.field_declaration:     ['data [4]f32', 'label string']
		.embedded_type:         ['Duo[int, string]']
		.interface_method:      ['call[T](value T) T']
	}
	shape := Shape.new(parsed.tree, expected.keys())
	for kind, texts in expected {
		assert shape.texts[kind] == texts
	}
}

fn test_repository_statement_boundaries_preserve_distinct_expressions() {
	statements := [
		'mut shared := false',
		'mut data := []u8{cap: 8} @[freed]',
		'data = allocate() @[freed]',
		'first() second()',
		'done = true break',
		'count := (bytes + size - 1)\n / size',
		'*left = 1\n *right = 2',
		'consume([[1, 2]\n []\n [3]])',
		'consume(["env", "KEY=" + ...args, program])',
		'decode[map[string]Item{}](text)',
		'decode[[]string{}](text)',
	]
	for statement in statements {
		input := Lexed.new('fn work() { ${statement} }')
		model := SyntaxModel{ input: input, entry: .file }
		parsed := model.check()!
		assert parsed.diagnostics.len == 0, statement
	}
	text := 'fn work() { a := []u8{} @[freed]\n next() }'
	parsed := EntryPoint.file.source(text)!
	shape := Shape.new(parsed.tree, [.local_declaration, .expression_statement])
	assert shape.texts[.local_declaration] == ['a := []u8{} @[freed]']
	assert shape.texts[.expression_statement] == ['next()']
}

fn test_repository_grammar_recovery_does_not_hide_malformed_input() {
	fragments := [
		'fn broken[T,, U]() {}',
		'fn broken[T pkg.]() {}',
		'fn broken() { a := allocate() @[freed',
		'interface Broken { data [4] }',
		'fn broken() { decode[[]string{](text) }',
		'fn broken() { count := value / }',
	]
	for fragment in fragments {
		input := Lexed.new(fragment + '\nfn next() {}')
		model := SyntaxModel{ input: input, entry: .file }
		parsed := model.check()!
		assert parsed.diagnostics.len > 0, fragment
		shape := Shape.new(parsed.tree, [.declaration_name])
		assert 'next' in shape.texts[.declaration_name], fragment
	}
}
