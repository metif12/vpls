module ast

import modules.syntax { Element, Kind }

@[noinit]
pub struct TypeRef {
pub:
	syntax Element
}

const type_kinds = [
	Kind.union_type,
	.named_type,
	.qualified_type,
	.generic_type,
	.reference_type,
	.option_type,
	.result_type,
	.modified_type,
	.variadic_type,
	.lifetime_type,
	.array_type,
	.fixed_array_type,
	.map_type,
	.channel_type,
	.thread_type,
	.parenthesized_type,
	.function_type,
	.typeof_type,
	.struct_type,
	.sum_type,
]!

pub fn TypeRef.cast(node Element) ?TypeRef {
	if node.kind !in type_kinds {
		return none
	}
	return TypeRef{node}
}

pub fn (t TypeRef) children() Children[TypeRef] {
	return Children.new[TypeRef](t.syntax)
}
