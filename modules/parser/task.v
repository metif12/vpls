module parser

import modules.syntax

enum Step as u8 {
	format_parts
	interpolation_close
	in_range
	sql_body
	sql_statements
	sql_from
	sql_into
	sql_clauses
	sql_clause_end
	sql_set
	sql_assignment_end
	asm_items
	asm_line
	asm_operand_end
	asm_parens
	asm_brackets
	asm_braces
	asm_constraint
	asm_constraint_end
	array_items
	array_separator
	typed_value
	construction_items
	construction_separator
	entry_value
	entry_end
	member_declaration
	global_binding
	lifetime_end
	comptime_body
	comptime_else
	comptime_items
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
	parentheses_end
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
	head
	pattern
	type_literal
	signature
	sql
	sql_dynamic
	field
	file
	member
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
		.function_generics, .function_parameters, .function_return,
		.function_body, .alias_value, .alias_end, .import_symbols,
		.names_first, .names, .name_separator,
		.member_declaration, .global_binding, .global_items,
		.attribute_sequence, .attribute_items, .attribute_separator,
		.aggregate_body, .aggregate_bases, .implements_items,
		.implements_separator, .member_items, .initializer {
			p.declaration(task)
		}
		.block_items, .statement, .statement_end, .statement_value,
		.values, .value_end, .assert_message, .block_start,
		.for_head, .for_condition, .for_update, .for_range {
			p.body(task)
		}
		.type_expression, .array_element, .map_value, .type_list,
		.type_items, .type_separator, .type_parameter, .parameter_end,
		.typeof_end, .lifetime_end {
			p.type_task(task)
		}
		.sql_body, .sql_statements, .sql_from, .sql_into, .sql_clauses,
		.sql_clause_end, .sql_set, .sql_assignment_end {
			p.sql_task(task)
		}
		.asm_items, .asm_line, .asm_operand_end, .asm_parens,
		.asm_brackets, .asm_braces, .asm_constraint, .asm_constraint_end {
			p.asm_task(task)
		}
		.arguments, .argument_end, .index_start, .index_end, .slice_end,
		.string_parts, .format_parts, .interpolation_end,
		.interpolation_close, .parentheses_end {
			p.delimited(task)
		}
		.array_items, .array_separator { p.array_items(task) }
		.typed_value { p.typed_value(task) }
		.construction_items, .construction_separator { p.construction_items(task) }
		.entry_value, .entry_end { p.entry_value(task) }
		.comptime_body, .comptime_else, .comptime_items { p.comptime_parts(task) }
		.expression { p.expression(task) }
		.tail { p.tail(task) }
		.in_range { p.in_range(task) }
		.complete { p.complete(task.marker, task.kind) }
		.if_condition { p.if_condition(task.marker) }
		.guard_names { p.guard_names(task.marker) }
		.if_else { p.if_else(task.marker) }
		.builtin_end, .builtin_type_end, .offset_field { p.builtin_end(task) }
		.lambda_names, .lambda_first, .lambda_separator, .lambda_body {
			p.lambda_parts(task)
		}
		.lock_clause, .lock_separator { p.lock_clause(task) }
		.select_branches { p.select_branches(task.marker) }
		.select_value { p.select_value(task.marker) }
		.match_body, .match_branches, .match_patterns,
		.match_separator, .match_range {
			p.matching(task)
		}
	}
}
