module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape, SyntaxModel }
import rand
import strings

const type_wrappers = {
	'[]':              Kind.array_type
	'& ':              .reference_type
	'?':               .option_type
	'!':               .result_type
	'chan ':           .channel_type
	'thread ':         .thread_type
	'map[string]':     .map_type
	'Box[':            .generic_type
	'fn() ':           .function_type
	'(':               .parenthesized_type
	'struct { value ': .struct_type
	'union { value ':  .union_type
}

const type_prefixes = type_wrappers.keys()

const type_suffixes = {
	Kind.generic_type:       ']'
	Kind.parenthesized_type: ')'
	Kind.struct_type:        ' }'
	Kind.union_type:         ' }'
}

const named_child = [Kind.named_type]

const parameter_child = [Kind.parameter_list]

const aggregate_children = [
	Kind.member_list,
	.field_declaration,
	.declaration_name,
]

const type_children = {
	Kind.generic_type:  named_child
	Kind.map_type:      named_child
	Kind.function_type: parameter_child
	Kind.struct_type:   aggregate_children
	Kind.union_type:    aggregate_children
}

fn Campaign.type_expression() ! {
	mut builder := strings.new_builder(0)
	mut suffixes := []Kind{}
	mut expected := []Kind{}
	for _ in 0 .. 1 + rand.intn(12)! {
		prefix := type_prefixes[rand.intn(type_prefixes.len)!]
		kind := type_wrappers[prefix]
		builder.write_string(prefix)
		suffixes << kind
		expected << kind
		expected << type_children[kind]
	}
	expected << .named_type
	builder.write_u8(`T`)
	for index := suffixes.len - 1; index >= 0; index-- {
		builder.write_string(type_suffixes[suffixes[index]])
	}
	source := builder.str()
	input := Lexed.new(source)
	parsed := EntryPoint.type_expression.parse(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .type_expression }
	model.verify(parsed)
	model.deterministic(parsed)!
	assert Shape.new(parsed.tree, []).kinds == expected, source
	predicate := Lexed.new('value is ${source}')
	assert EntryPoint.expression.parse(predicate)!.diagnostics.len == 0, source
	Campaign.parse_mutation(source)!
}
