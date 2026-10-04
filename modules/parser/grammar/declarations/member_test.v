module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_trailing_attributes_are_children_of_the_field() {
	source := "struct Item {\n value int = 1 @[json: 'v'; required]\n}"
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.struct_declaration,
		.declaration_name,
		.member_list,
		.field_declaration,
		.declaration_name,
		.named_type,
		.literal,
		.attribute_list,
		.attribute,
		.string_expression,
		.attribute,
	]
	shape := Shape.new(parsed.tree, [.field_declaration, .attribute])
	assert shape.kinds == expected
	fields := ["value int = 1 @[json: 'v'; required]"]
	assert shape.texts[.field_declaration] == fields
	assert shape.texts[.attribute] == ["json: 'v'", 'required']
}

fn test_member_kinds_reuse_attribute_group_parsing() {
	sources := [
		'struct Item { value int @[required] }',
		'union Value { raw u64 @[custom] }',
		'enum State { ready @[custom]; done = 2 @[custom] }',
		'interface Reader { read() !int @[custom] }',
		'interface Reader { value int @[custom] }',
		'struct Item { Base @[custom] }',
		'struct Item { pkg.Base[T] @[custom] }',
		'struct Item { left, right int @[custom] }',
		'struct Item { callback fn (int) int @[custom] }',
		'struct Item { data [count + 1]u8 @[custom] }',
		'type Item = struct { value int @[custom] }',
	]
	for source in sources {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_member_attributes_follow_complete_default_expressions() {
	values := [
		'fetch() or { 0 }',
		'if ready { 1 } else { 2 }',
		'match mode { 0 { 1 } else { 2 } }',
		'fn () int { return 1 }()',
		"'value: \${value}'",
	]
	for value in values {
		field := 'value int = ${value} @[custom]'
		source := 'struct Item { ${field}\n next int }'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, value
		shape := Shape.new(parsed.tree, [.field_declaration])
		assert shape.texts[.field_declaration] == [field, 'next int']
	}
}

fn test_member_attributes_keep_nested_aggregate_ownership() {
	source := 'struct Outer {\n nested struct {\n' +
		'  value int @[inner]\n } @[outer]\n}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut walk := parsed.tree.walk()
	mut attributes := []string{}
	for element in walk {
		if element.kind != .field_declaration {
			continue
		}
		mut children := element.children()
		for child in children {
			if child.kind != .attribute_list {
				continue
			}
			attributes << child.text().trim_space()
		}
	}
	assert attributes == ['@[outer]', '@[inner]']
}

fn test_member_attribute_line_boundaries_preserve_following_declarations() {
	for ending in ['\n', '\r\n', '\r'] {
		source := 'struct Item {\n value int @[\n custom;\n other(1)\n]\n' +
			'pub:\n next int @[a] @[b]; last int\n}\n@[inline]\nfn next() {}'
		parsed := Parse.file(Lexed.new(source.replace('\n', ending)))!
		assert parsed.diagnostics.len == 0
		shape := Shape.new(parsed.tree, [.attribute])
		expected := ['custom', 'other(1)', 'a', 'b', 'inline']
		assert shape.texts[.attribute] == expected
		assert shape.kinds.filter(it == .member_section).len == 1
	}
	source := 'struct Broken { value int\n@[inline]\nfn next() {}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	shape := Shape.new(parsed.tree, [.function_declaration, .field_declaration])
	assert shape.texts[.function_declaration] == ['@[inline]\nfn next() {}']
	assert shape.texts[.field_declaration] == ['value int']
}

fn test_broken_member_attributes_keep_member_and_outer_closer() {
	attributes := ['@[', '@[custom(', '@[custom(value:', '@[value:', '@[]']
	for attribute in attributes {
		source := 'struct Item { value int ${attribute}\n}\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, attribute
		shape := Shape.new(parsed.tree, [.declaration_name])
		assert shape.texts[.declaration_name] == ['Item', 'value', 'next']
		assert shape.kinds.filter(it == .field_declaration).len == 1
	}
	source := 'struct Item { value int @[custom] = 1 }'
	assert Parse.file(Lexed.new(source))!.diagnostics.len > 0
}

fn test_deep_member_attributes_use_existing_task_storage() {
	depth := 10000
	prefix := 'struct Item { ' + 'nested struct { '.repeat(depth)
	closed := prefix + 'value int @[leaf]' + ' } @[custom]'.repeat(depth) + ' }'
	parsed := Parse.file(Lexed.new(closed))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it == .attribute_list).len == depth + 1
	broken := prefix + 'value int @[leaf'
	assert Parse.file(Lexed.new(broken))!.diagnostics.len == depth + 2
}

fn test_prefix_metadata_and_contextual_member_names() {
	source := 'struct Item {\n@[required]\ntype int\n' +
		'@[custom]\nData [4]u8\n}\n' +
		'__global (\n@[weak]\nvalue int = 1 @[mark]\n)\n' +
		'interface Reader { content []Item\nread[T](value T) T }\n' +
		'fn (item Item) select() int { return item.type }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, parsed.diagnostics.str()
	shape := Shape.new(parsed.tree, [.attribute, .field_declaration])
	assert shape.texts[.attribute] == ['required', 'custom', 'weak', 'mark']
	expected := [
		'@[required]\ntype int',
		'@[custom]\nData [4]u8',
		'content []Item',
	]
	assert shape.texts[.field_declaration] == expected
}
