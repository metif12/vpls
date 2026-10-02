module hir

import modules.syntax { Kind }

enum BodyRule as u8 {
	skip
	reference
	type_reference
	member
	scope
	initializer
	branch
	select_arm
	assembly_operand
	reflection_loop
	conditional_regions
	sql_region
	handler
	closure
	lambda
	type_declaration
	call
	construction
	array
	aggregate
	builtin
	children
}

const body_rules = BodyRule.table({
	Kind.name:                   BodyRule.reference
	Kind.enum_variant:           BodyRule.children
	Kind.comptime_for:           BodyRule.reflection_loop
	Kind.comptime_if:            BodyRule.conditional_regions
	Kind.comptime_block:         BodyRule.scope
	Kind.comptime_member:        BodyRule.children
	Kind.sql_expression:         BodyRule.children
	Kind.sql_body:               BodyRule.children
	Kind.sql_statement:          BodyRule.sql_region
	Kind.sql_clause:             BodyRule.sql_region
	Kind.select_expression:      BodyRule.children
	Kind.select_body:            BodyRule.children
	Kind.select_branch:          BodyRule.select_arm
	Kind.lock_expression:        BodyRule.children
	Kind.lock_clause:            BodyRule.children
	Kind.asm_expression:         BodyRule.children
	Kind.asm_outputs:            BodyRule.children
	Kind.asm_inputs:             BodyRule.children
	Kind.asm_constraint:         BodyRule.assembly_operand
	Kind.struct_type:            BodyRule.aggregate
	Kind.union_type:             BodyRule.aggregate
	Kind.member_list:            BodyRule.children
	Kind.member_section:         BodyRule.children
	Kind.field_declaration:      BodyRule.children
	Kind.embedded_type:          BodyRule.children
	Kind.named_type:             BodyRule.type_reference
	Kind.qualified_type:         BodyRule.type_reference
	Kind.generic_type:           BodyRule.children
	Kind.reference_type:         BodyRule.children
	Kind.option_type:            BodyRule.children
	Kind.result_type:            BodyRule.children
	Kind.modified_type:          BodyRule.children
	Kind.variadic_type:          BodyRule.children
	Kind.lifetime_type:          BodyRule.children
	Kind.array_type:             BodyRule.children
	Kind.fixed_array_type:       BodyRule.children
	Kind.map_type:               BodyRule.children
	Kind.channel_type:           BodyRule.children
	Kind.thread_type:            BodyRule.children
	Kind.parenthesized_type:     BodyRule.children
	Kind.function_type:          BodyRule.children
	Kind.sum_type:               BodyRule.children
	Kind.parameter:              BodyRule.children
	Kind.parameter_list:         BodyRule.children
	Kind.declaration_parameters: BodyRule.children
	Kind.type_argument:          BodyRule.children
	Kind.implements_clause:      BodyRule.children
	Kind.type_expression:        BodyRule.children
	Kind.channel_expression:     BodyRule.children
	Kind.typeof_type:            BodyRule.children
	Kind.array_initializer:      BodyRule.array
	Kind.builtin_expression:     BodyRule.builtin
	Kind.bracket_application:    BodyRule.children
	Kind.block:                  BodyRule.scope
	Kind.for_statement:          BodyRule.scope
	Kind.match_branch:           BodyRule.scope
	Kind.local_declaration:      BodyRule.initializer
	Kind.iterator_clause:        BodyRule.initializer
	Kind.if_expression:          BodyRule.branch
	Kind.or_expression:          BodyRule.handler
	Kind.function_expression:    BodyRule.closure
	Kind.lambda_expression:      BodyRule.lambda
	Kind.struct_declaration:     BodyRule.type_declaration
	Kind.union_declaration:      BodyRule.type_declaration
	Kind.enum_declaration:       BodyRule.type_declaration
	Kind.type_declaration:       BodyRule.type_declaration
	Kind.interface_declaration:  BodyRule.type_declaration
	Kind.call_expression:        BodyRule.call
	Kind.struct_expression:      BodyRule.construction
	Kind.assignment_statement:   BodyRule.children
	Kind.return_statement:       BodyRule.children
	Kind.defer_statement:        BodyRule.children
	Kind.assert_statement:       BodyRule.children
	Kind.unsafe_expression:      BodyRule.children
	Kind.labeled_statement:      BodyRule.children
	Kind.condition_clause:       BodyRule.children
	Kind.for_clause:             BodyRule.children
	Kind.range_expression:       BodyRule.children
	Kind.cast_expression:        BodyRule.children
	Kind.type_test_expression:   BodyRule.children
	Kind.match_expression:       BodyRule.children
	Kind.match_body:             BodyRule.children
	Kind.expression_statement:   BodyRule.children
	Kind.expression_list:        BodyRule.children
	Kind.prefix_expression:      BodyRule.children
	Kind.binary_expression:      BodyRule.children
	Kind.postfix_expression:     BodyRule.children
	Kind.group_expression:       BodyRule.children
	Kind.map_expression:         BodyRule.children
	Kind.member_expression:      BodyRule.member
	Kind.index_expression:       BodyRule.children
	Kind.slice_expression:       BodyRule.children
	Kind.string_expression:      BodyRule.children
	Kind.interpolation:          BodyRule.children
	Kind.argument:               BodyRule.children
	Kind.array_literal:          BodyRule.children
	Kind.construction_body:      BodyRule.children
	Kind.field_initializer:      BodyRule.children
	Kind.map_entry:              BodyRule.children
	Kind.update_expression:      BodyRule.children
	Kind.launch_expression:      BodyRule.children
	Kind.send_expression:        BodyRule.children
})

fn BodyRule.table(rules map[Kind]BodyRule) []BodyRule {
	mut count := 0
	$for value in Kind.values {
		count = int_max(count, int(value.value) + 1)
	}
	mut table := []BodyRule{len: count}
	for kind, rule in rules {
		table[int(kind)] = rule
	}
	return table
}
