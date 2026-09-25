module parser

import modules.syntax

enum Step as u8 {
	file_items
	file_declaration
	attribute_sequence
	attribute_items
	attribute_separator
	global_items
	if_condition
	guard_names
	builtin_end
	builtin_type_end
	offset_field
	lambda_names
	lambda_first
	lambda_separator
	lambda_body
	lock_clause
	lock_separator
	select_branches
	select_value
	if_else
	match_body
	match_branches
	match_patterns
	match_separator
	match_range
	for_head
	for_condition
	for_update
	for_range
	block_start
	aggregate_body
	aggregate_bases
	implements_items
	implements_separator
	member_items
	initializer
	function_name
	function_generics
	function_parameters
	function_return
	function_body
	alias_value
	alias_end
	import_symbols
	names_first
	names
	name_separator
	block_items
	statement
	statement_end
	statement_value
	assert_message
	values
	value_end
	expression
	tail
	complete
	group_end
	arguments
	argument_end
	index_start
	index_end
	slice_end
	string_parts
	interpolation_end
	type_expression
	array_element
	map_value
	type_list
	type_items
	type_separator
	type_parameter
	parameter_end
	typeof_end
}

enum Context as u8 {
	nested
	line
	iterator
}

struct Task {
	step    Step
	power   Power
	kind    syntax.Kind
	context Context
	marker  int
}

fn (mut p Parser) run(task Task) {
	match task.step {
		.file_items, .file_declaration, .function_name,
		.function_generics, .function_parameters,
		.function_return, .function_body, .alias_value, .alias_end,
		.import_symbols, .names_first, .names, .name_separator {
			p.declaration(task)
		}
		.block_items, .statement, .statement_end, .statement_value,
		.values, .value_end {
			p.body(task)
		}
		.assert_message { p.assert_message(task.marker) }
		.attribute_sequence { p.attribute_sequence(task) }
		.attribute_items, .attribute_separator { p.attribute_list(task) }
		.global_items { p.global_items(task.marker) }
		.expression { p.expression(task) }
		.if_condition { p.if_condition(task.marker) }
		.guard_names { p.guard_names(task.marker) }
		.builtin_end, .builtin_type_end, .offset_field { p.builtin_end(task) }
		.lambda_names, .lambda_first, .lambda_separator, .lambda_body {
			p.lambda_parts(task)
		}
		.lock_clause, .lock_separator { p.lock_clause(task) }
		.select_branches { p.select_branches(task.marker) }
		.select_value { p.select_value(task.marker) }
		.if_else { p.if_else(task.marker) }
		.match_body, .match_branches, .match_patterns,
		.match_separator, .match_range {
			p.matching(task)
		}
		.for_head { p.for_head(task) }
		.for_condition { p.for_condition(task.marker) }
		.for_update { p.for_update(task.marker) }
		.for_range { p.for_range(task.marker) }
		.block_start { p.block() }
		.aggregate_body { p.aggregate_body(task) }
		.aggregate_bases { p.aggregate_bases(task) }
		.implements_items, .implements_separator { p.implements_items(task) }
		.member_items { p.member_items(task) }
		.initializer { p.initializer() }
		.tail { p.tail(task) }
		.complete { p.complete(task.marker, task.kind) }
		.group_end {
			p.expect(.right_paren)
			p.complete(task.marker, .group_expression)
		}
		.arguments, .argument_end { p.arguments(task) }
		.index_start { p.index_start(task.marker) }
		.index_end { p.index_end(task.marker) }
		.slice_end {
			p.expect(.right_bracket)
			p.complete(task.marker, .slice_expression)
		}
		.string_parts { p.string_parts(task.marker) }
		.type_expression { p.type_expression() }
		.array_element, .map_value { p.type_element(task) }
		.type_list, .type_items, .type_separator { p.type_items(task) }
		.type_parameter { p.type_parameter(task) }
		.parameter_end { p.parameter_end(task.marker) }
		.typeof_end {
			p.expect(.right_paren)
			p.type_qualification()
			p.complete(task.marker, .typeof_type)
		}
		.interpolation_end {
			if p.current() == .colon {
				p.format_spec()
			}
			p.expect(.interpolation_end)
			p.complete(task.marker, .interpolation)
		}
	}
}
