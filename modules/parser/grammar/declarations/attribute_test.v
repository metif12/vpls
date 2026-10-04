module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_attributes_belong_to_their_declaration() {
	source := '@[inline; aligned: 8]\npub fn work() {}\nfn next() {}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.function_declaration,
		.attribute_list,
		.attribute,
		.attribute,
		.literal,
		.declaration_name,
		.declaration_parameters,
		.block,
		.function_declaration,
		.declaration_name,
		.declaration_parameters,
		.block,
	]
	shape := Shape.new(parsed.tree, [.attribute])
	assert shape.kinds == expected
	assert shape.texts[.attribute] == ['inline', 'aligned: 8']
	mut declarations := parsed.tree.root().children()
	first := declarations.next()?
	assert first.text() == '@[inline; aligned: 8]\npub fn work() {}\n'
	assert declarations.next()?.text() == 'fn next() {}'
}

fn test_attribute_arguments_keep_labels_and_expression_structure() {
	source := "@[deprecated('old', after: '2026'); custom(code: 2 + 3)]\n" +
		'fn work() {}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	expected := [
		Kind.function_declaration,
		.attribute_list,
		.attribute,
		.attribute_arguments,
		.attribute_argument,
		.string_expression,
		.attribute_argument,
		.string_expression,
		.attribute,
		.attribute_arguments,
		.attribute_argument,
		.binary_expression,
		.literal,
		.literal,
		.declaration_name,
		.declaration_parameters,
		.block,
	]
	shape := Shape.new(parsed.tree, [.attribute_argument])
	assert shape.kinds == expected
	argument_texts := ["'old'", "after: '2026'", 'code: 2 + 3']
	assert shape.texts[.attribute_argument] == argument_texts
}

fn test_file_declaration_kinds_share_attribute_parsing() {
	declarations := [
		'module sample',
		'import os',
		'const limit = 1',
		'type Count = int',
		'struct Item {}',
		'union Value {}',
		'enum Status { ready }',
		'interface Reader { read() !int }',
		'fn (item Item) read() {}',
		'fn C.read(int) int',
		'__global value int',
		'pub __global (value int)',
	]
	for declaration in declarations {
		source := '@[custom]\n' + declaration
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, declaration
		mut items := parsed.tree.root().children()
		item := items.next()?
		assert item.text() == source
		mut children := item.children()
		assert children.next()?.kind == .attribute_list
	}
}

fn test_conditional_attributes_preserve_conditions_without_selecting_code() {
	conditions := ['linux', '!windows', 'custom ?', 'linux && (amd64 || arm64)']
	text_kinds := [Kind.attribute_condition, .declaration_name]
	for condition in conditions {
		source := '@[if ${condition}]\nfn work() {}\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, condition
		shape := Shape.new(parsed.tree, text_kinds)
		assert shape.texts[.attribute_condition] == ['if ' + condition]
		assert shape.texts[.declaration_name] == ['work', 'next']
	}
}

fn test_attribute_forms_and_line_endings() {
	attributes := [
		'@[unsafe; struct; fn; type: named]',
		"@['custom'; r'raw'; 123]",
		'@[custom(); other(first, label: second,)]',
		'@[value: calculate(1, nested(2))]',
		'@[custom(value: fn () int { return 1 })]',
		'@[if linux; inline]',
		'@[inline]\n@[custom: 1]',
		'@[inline]; @[custom: 1];',
		'@[\ninline;\ncustom(\nvalue: 1,\n)\n]',
	]
	for attributes_source in attributes {
		text := attributes_source + '\nfn work() {}'
		for ending in ['\n', '\r\n', '\r'] {
			source := text.replace('\n', ending)
			parsed := Parse.file(Lexed.new(source))!
			assert parsed.diagnostics.len == 0, source
			assert parsed.tree.root().text() == source
		}
	}
}

fn test_attribute_recovery_keeps_annotated_declaration() {
	prefixes := [
		'@[',
		'@[inline',
		'@[value:',
		'@[if',
		'@[custom(',
		'@[custom(label:',
		'@[custom(value: nested(',
	]
	for prefix in prefixes {
		source := prefix + '\npub fn work() {}\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		shape := Shape.new(parsed.tree, [.declaration_name])
		assert shape.texts[.declaration_name] == ['work', 'next'], prefix
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == .function_declaration
		assert items.next()?.text() == 'fn next() {}'
	}
}

fn test_attribute_start_recovers_from_unclosed_previous_constructs() {
	prefixes := [
		'fn broken() { call(',
		'__global (value int',
		'struct Broken {',
	]
	text_kinds := [Kind.attribute_list, .function_declaration]
	attributes := ['@[inline]', '@[custom: items#[0]]']
	for prefix in prefixes {
		for attribute in attributes {
			function := attribute + '\nfn next() {}'
			source := prefix + '\n' + function
			parsed := Parse.file(Lexed.new(source))!
			assert parsed.diagnostics.len > 0, prefix
			shape := Shape.new(parsed.tree, text_kinds)
			assert shape.texts[.attribute_list] == [attribute]
			functions := shape.texts[.function_declaration]
			assert functions.last() == function
		}
	}
}

fn test_invalid_attribute_elements_and_missing_values_make_progress() {
	attributes := [
		'@[]',
		'@[inline;]',
		'@[inline other]',
		'@[inline, other]',
		'@[value:]',
		'@[if]',
		'@[custom(label:)]',
		'@[custom(:)]',
		'@[custom(..)]',
		'@[custom(,)]',
		'@[custom(1 2)]',
	]
	for attribute in attributes {
		source := attribute + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, attribute
		shape := Shape.new(parsed.tree, [.declaration_name])
		assert shape.texts[.declaration_name] == ['next'], attribute
		assert parsed.tree.root().text() == source
	}
	for source in ['@[inline]', '@[', '@[custom('] {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0
		assert parsed.tree.root().text() == source
	}
}

fn test_long_attribute_lists_and_nested_arguments_use_task_storage() {
	count := 10000
	list := '@[' + 'custom;'.repeat(count - 1) + 'custom]\nfn work() {}'
	parsed := Parse.file(Lexed.new(list))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it == .attribute).len == count
	groups := '@[custom]\n'.repeat(count) + 'fn work() {}'
	assert Parse.file(Lexed.new(groups))!.diagnostics.len == 0
	value := 'f('.repeat(count) + '0' + ')'.repeat(count)
	source := '@[custom(value: ${value})]\nfn work() {}'
	assert Parse.file(Lexed.new(source))!.diagnostics.len == 0
}
