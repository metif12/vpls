module hir

import modules.syntax { Kind }

enum BodyRule as u8 {
	skip
	reference
	scope
	initializer
	branch
	handler
	closure
	lambda
	type_names
	call
	construction
	children
}

const body_rules = BodyRule.table({
	Kind.name:                 BodyRule.reference
	Kind.block:                .scope
	Kind.for_statement:        .scope
	Kind.match_branch:         .scope
	Kind.local_declaration:    .initializer
	Kind.iterator_clause:      .initializer
	Kind.if_expression:        .branch
	Kind.or_expression:        .handler
	Kind.function_expression:  .closure
	Kind.lambda_expression:    .lambda
	Kind.struct_declaration:   .type_names
	Kind.union_declaration:    .type_names
	Kind.enum_declaration:     .type_names
	Kind.type_declaration:     .type_names
	Kind.call_expression:      .call
	Kind.struct_expression:    .construction
	Kind.assignment_statement: .children
	Kind.return_statement:     .children
	Kind.defer_statement:      .children
	Kind.assert_statement:     .children
	Kind.unsafe_expression:    .children
	Kind.labeled_statement:    .children
	Kind.condition_clause:     .children
	Kind.for_clause:           .children
	Kind.range_expression:     .children
	Kind.cast_expression:      .children
	Kind.type_test_expression: .children
	Kind.match_expression:     .children
	Kind.match_body:           .children
	Kind.expression_statement: .children
	Kind.expression_list:      .children
	Kind.prefix_expression:    .children
	Kind.binary_expression:    .children
	Kind.postfix_expression:   .children
	Kind.group_expression:     .children
	Kind.map_expression:       .children
	Kind.member_expression:    .children
	Kind.index_expression:     .children
	Kind.slice_expression:     .children
	Kind.string_expression:    .children
	Kind.interpolation:        .children
	Kind.argument:             .children
	Kind.array_literal:        .children
	Kind.construction_body:    .children
	Kind.field_initializer:    .children
	Kind.map_entry:            .children
	Kind.update_expression:    .children
	Kind.launch_expression:    .children
	Kind.send_expression:      .children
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
