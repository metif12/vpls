module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }

fn test_type_forms_have_distinct_nodes() {
	cases := {
		'int':                             Kind.named_type
		'C.FILE':                          .qualified_type
		'pkg.sub.Type':                    .qualified_type
		'Box[int, []string]':              .generic_type
		'&T':                              .reference_type
		'&&T':                             .reference_type
		'?T':                              .option_type
		'!T':                              .result_type
		'!':                               .result_type
		'?':                               .option_type
		'[]T':                             .array_type
		'[n + 1]T':                        .fixed_array_type
		'map[string][]T':                  .map_type
		'chan &T':                         .channel_type
		'thread':                          .thread_type
		'thread (int, string)':            .thread_type
		'shared []int':                    .modified_type
		'atomic int':                      .modified_type
		'...string':                       .variadic_type
		'(T)':                             .parenthesized_type
		'(T, U)':                          .parenthesized_type
		'fn()':                            .function_type
		'fn(mut State, ...string) !':      .function_type
		'fn(x int, cb fn(int) ![]string)': .function_type
		'typeof(f(x)).element_type':       .typeof_type
		'@map':                            .named_type
	}
	for source, kind in cases {
		input := Lexed.new(source)
		parsed := Parse.type_expression(input)!
		assert parsed.lexical.len == 0, source
		assert parsed.diagnostics.len == 0, source
		mut children := parsed.tree.root().children()
		assert children.next()?.kind == kind, source
		assert parsed.tree.root().text() == source
	}
}

fn test_nested_type_structure_and_array_length_expression() {
	collection := [
		Kind.option_type,
		.array_type,
		.reference_type,
		.generic_type,
		.qualified_type,
		.named_type,
	]
	channel := [
		Kind.map_type,
		.named_type,
		.channel_type,
		.option_type,
		.qualified_type,
	]
	fixed := [
		Kind.fixed_array_type,
		.binary_expression,
		.literal,
		.name,
		.named_type,
	]
	cases := {
		'?[]&pkg.Item[int]':          collection
		'map[string]chan ?pkg.Event': channel
		'[2 + n]int':                 fixed
	}
	for source, expected in cases {
		parsed := Parse.type_expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0
		mut actual := []Kind{}
		mut walk := parsed.tree.walk()
		for element in walk {
			if element.kind !in [.root, .token] {
				actual << element.kind
			}
		}
		assert actual == expected, source
	}
}

fn test_function_parameter_names_are_separate_from_types() {
	source := 'fn(mut state State, cb fn([]u8) !int, chan int) ?(int, string)'
	parsed := Parse.type_expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut names := []string{}
	mut channels := 0
	mut functions := 0
	mut walk := parsed.tree.walk()
	for element in walk {
		match element.kind {
			.parameter_name { names << element.text().trim_space() }
			.channel_type { channels++ }
			.function_type { functions++ }
			else {}
		}
	}
	assert names == ['state', 'cb']
	assert channels == 1
	assert functions == 2
}

fn test_type_operators_preserve_expression_precedence() {
	comparison := [
		Kind.binary_expression,
		.type_test_expression,
		.name,
		.array_type,
		.named_type,
		.name,
	]
	cast := [
		Kind.binary_expression,
		.name,
		.cast_expression,
		.name,
		.reference_type,
		.named_type,
	]
	negated := [
		Kind.type_test_expression,
		.name,
		.map_type,
		.named_type,
		.named_type,
	]
	membership := [Kind.binary_expression, .name, .name]
	cases := {
		'data is []int && ready':   comparison
		'value + other as &T':      cast
		'value !is map[string]int': negated
		'value !in items':          membership
	}
	for source, expected in cases {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0
		mut actual := []Kind{}
		mut walk := parsed.tree.walk()
		for element in walk {
			if element.kind !in [.root, .token] {
				actual << element.kind
			}
		}
		assert actual == expected, source
	}
}

fn test_incomplete_types_are_lossless_and_diagnostic() {
	sources := [
		'',
		'&',
		'[]',
		'[n + ]T',
		'map',
		'map[]int',
		'chan',
		'Box[]',
		'Box[T U]',
		'pkg.',
		'()',
		'fn(',
		'fn(mut)',
		'fn(nil T)',
		'fn(int;)',
		'Box[map[string]T',
		'typeof(',
	]
	for source in sources {
		parsed := Parse.type_expression(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, source
		assert parsed.tree.root().text() == source
		mut walk := parsed.tree.walk()
		for element in walk {
			if element.kind == .missing {
				assert element.start == element.end
			}
		}
	}
}

fn test_type_recovery_preserves_enclosing_parameter_list() {
	source := 'fn(Box[int, string) !bool'
	parsed := Parse.type_expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].expected == .right_bracket
	mut results := 0
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind == .result_type {
			assert element.text() == '!bool'
			results++
		}
	}
	assert results == 1
}

fn test_type_and_expression_entries_do_not_share_bracket_meaning() {
	input := Lexed.new('Box[T]')
	mut typed := Parse.type_expression(input)!.tree.root().children()
	mut expression := Parse.expression(input)!.tree.root().children()
	assert typed.next()?.kind == .generic_type
	assert expression.next()?.kind == .index_expression
}

fn test_deep_types_use_the_existing_task_stack() {
	depth := 10000
	sources := [
		'?[]'.repeat(depth) + 'T',
		'Box['.repeat(depth) + 'T' + ']'.repeat(depth),
		'fn('.repeat(depth) + 'T' + ')'.repeat(depth),
		'map[string]'.repeat(depth) + 'T',
	]
	for source in sources {
		parsed := Parse.type_expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0
		assert parsed.tree.root().end == source.len
	}
	source := 'Box['.repeat(depth) + 'T'
	parsed := Parse.type_expression(Lexed.new(source))!
	assert parsed.diagnostics.len == depth
	for diagnostic in parsed.diagnostics {
		assert diagnostic.expected == .right_bracket
		assert diagnostic.start == source.len
	}
}
