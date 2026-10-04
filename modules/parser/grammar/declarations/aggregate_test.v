module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_aggregate_declarations_have_distinct_nodes() {
	cases := {
		'pub struct Point { x int }':         Kind.struct_declaration
		'pub union Bits { i int; f f64 }':    .union_declaration
		'pub enum Color { red; blue }':       .enum_declaration
		'pub interface Reader { read() }':    .interface_declaration
		'struct C.FILE':                      .foreign_struct
		'union C.Value { i int; p voidptr }': .foreign_union
		'struct JS.Object {}':                .foreign_struct
	}
	for source, expected in cases {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == expected
		assert parsed.tree.root().text() == source
	}
}

fn test_fields_sections_and_embedded_types_preserve_structure() {
	source := 'struct Box[T] {\n' +
		' Base\n pkg.Item[T]\n Other[T]\n' +
		'pub:\n x, y int\n' +
		'pub mut:\n values []T\n' +
		'mut:\n count int = 2 + 3\n' +
		'module:\n callback fn(int) !T\n' +
		'__global:\n shared_value shared T\n' +
		'}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, '${parsed.diagnostics}'
	shape := Shape.new(parsed.tree, [.declaration_name])
	member_kinds := [Kind.member_section, .field_declaration, .embedded_type]
	members := shape.kinds.filter(it in member_kinds)
	expected := [
		Kind.embedded_type,
		.embedded_type,
		.embedded_type,
		.member_section,
		.field_declaration,
		.member_section,
		.field_declaration,
		.member_section,
		.field_declaration,
		.member_section,
		.field_declaration,
		.member_section,
		.field_declaration,
	]
	expected_names := [
		'Box',
		'x',
		'y',
		'values',
		'count',
		'callback',
		'shared_value',
	]
	assert members == expected
	assert shape.texts[.declaration_name] == expected_names
}

fn test_enum_backing_type_and_values() {
	source := 'enum Flags as u64 {\n first = 1 << 3\n' +
		' second\n third = first | 16\n}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.enum_variant, .named_type])
	expected := ['first = 1 << 3', 'second', 'third = first | 16']
	assert shape.texts[.enum_variant] == expected
	assert shape.texts[.named_type] == ['u64']
}

fn test_interface_fields_methods_and_embedded_interfaces() {
	source := 'interface Reader[T] {\n' +
		' io.Closer\n value T\n' +
		' read(mut buffer []u8, int) !int\n' +
		' ready() bool\n reset()\n' +
		'mut:\n update(value T)\n' +
		'}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, '${parsed.diagnostics}'
	shape := Shape.new(parsed.tree, [.interface_method, .parameter_name])
	expected := [
		'read(mut buffer []u8, int) !int',
		'ready() bool',
		'reset()',
		'update(value T)',
	]
	assert shape.texts[.interface_method] == expected
	assert shape.texts[.parameter_name] == ['buffer', 'value']
}

fn test_anonymous_aggregates_compose_with_type_grammar() {
	sources := [
		'struct { value int }',
		'union { number f64; address voidptr }',
		'?[]struct { nested union { x int; y f64 } }',
		'fn(struct { x int }) !union { x int; y f64 }',
		'Box[struct { value map[string][]T }]',
	]
	for source in sources {
		parsed := Parse.type_expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
	file := 'type Item = struct { value int }\n' +
		'fn get() struct { value int } {}'
	assert Parse.file(Lexed.new(file))!.diagnostics.len == 0
}

fn test_aggregate_recovery_preserves_following_declarations() {
	prefixes := [
		'struct',
		'struct Broken',
		'struct Broken[T',
		'struct Broken { x',
		'struct Broken { x []',
		'struct Broken { x int =',
		'struct Broken { x struct { y union { z int',
		'union Broken { x int',
		'enum Broken as',
		'enum Broken { value =',
		'interface Broken { read(x []u8',
		'interface Broken { read() !',
	]
	for prefix in prefixes {
		source := prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		assert parsed.tree.root().text() == source
		mut items := parsed.tree.root().children()
		assert items.next()?.kind != .function_declaration
		function := items.next()?
		assert function.kind == .function_declaration, prefix
		assert function.text() == 'fn next() {}', prefix
	}
}

fn test_deep_anonymous_members_use_task_storage() {
	depth := 10000
	prefix := 'struct { value '.repeat(depth) + 'int'
	closed := Parse.type_expression(Lexed.new(prefix + '}'.repeat(depth)))!
	assert closed.diagnostics.len == 0
	open := Parse.type_expression(Lexed.new(prefix))!
	assert open.diagnostics.len == depth
	assert open.tree.root().end == prefix.len
}

fn test_member_newlines_defaults_and_unexpected_tokens() {
	valid := [
		'struct Data { a int b int }',
		'struct Data { a [2]int\n b []int\n c fn()\n d int }',
		'struct Data { a int =\n 1 +\n 2\r b int\r\n}',
		'interface Job { run() !\n next() }',
		'enum Value { first = (1\n + 2)\n second }',
	]
	for source in valid {
		assert Parse.file(Lexed.new(source))!.diagnostics.len == 0, source
	}
	invalid := [
		'struct Data { a int\n = 1 }',
		'struct Data { pub mut value int }',
		'struct Data { ) ] , : }',
		'enum Value { first = }',
		'interface Job { run() {} }',
	]
	for source in invalid {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_aggregate_extensions_share_type_and_signature_parsing() {
	source := 'struct Item[T] implements Reader[T], pkg.Writer {\n' +
		'pub module_mut:\n volatile state int @[custom]\n}\n' +
		'interface Reader { read[T](value T) !T @[custom] }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	text_kinds := [Kind.implements_clause, .member_section, .interface_method]
	shape := Shape.new(parsed.tree, text_kinds)
	clause := 'implements Reader[T], pkg.Writer'
	assert shape.texts[.implements_clause] == [clause]
	assert shape.texts[.member_section] == ['pub module_mut:']
	assert shape.texts[.interface_method] == ['read[T](value T) !T @[custom]']
	assert shape.kinds.filter(it == .generic_parameters).len == 2
	union_source := 'union Value implements Reader { volatile data int }'
	assert Parse.file(Lexed.new(union_source))!.diagnostics.len == 0
}

fn test_volatile_name_and_modifier_have_distinct_field_names() {
	source := 'struct Item { volatile int\n volatile state int\n' +
		' volatile int = 1\n volatile int @[custom]\n}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.declaration_name])
	expected := ['Item', 'volatile', 'state', 'volatile', 'volatile']
	assert shape.texts[.declaration_name] == expected
}

fn test_reference_embeddings_use_type_grammar_and_recover_at_members() {
	content := 'struct Outer { &api.Inner\n&&Base\npub: value int }'
	parsed := Parse.file(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.embedded_type, .field_declaration])
	expected := ['&api.Inner', '&&Base']
	assert shape.texts[.embedded_type] == expected
	assert shape.texts[.field_declaration] == ['value int']
	assert parsed.tree.root().text() == content
	broken := 'struct Outer { &\n}\nfn next() {}'
	recovered := Parse.file(Lexed.new(broken))!
	assert recovered.diagnostics.len > 0
	assert recovered.tree.root().text() == broken
	mut children := recovered.tree.root().children()
	assert children.next()?.kind == .struct_declaration
	assert children.next()?.kind == .function_declaration
}
