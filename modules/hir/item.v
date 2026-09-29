module hir

import modules.syntax { Kind }

@[flag]
pub enum Modifiers as u8 {
	exported
	conditional
	method
}

pub struct Item {
pub:
	kind       Kind
	names      []string
	receiver   string
	parent     int = -1
	signature  string
	modifiers  Modifiers
	parameters TypeParameters = empty_parameters
}

pub struct Span {
pub:
	start int
	end   int
}

pub struct Origin {
pub:
	range      Span
	names      []Span
	body       ?Span
	parameters []Span
}

@[noinit]
pub struct Surface {
pub:
	items   []Item
	origins []Origin
	imports map[int]Import
}

const item_kinds = [
	Kind.module_declaration,
	.import_declaration,
	.directive,
	.function_declaration,
	.foreign_function,
	.interface_method,
	.struct_declaration,
	.union_declaration,
	.foreign_struct,
	.foreign_union,
	.enum_declaration,
	.interface_declaration,
	.type_declaration,
	.field_declaration,
	.enum_variant,
	.const_declaration,
	.global_binding,
	.global_declaration,
	.global_list,
	.member_list,
	.member_section,
	.embedded_type,
	.struct_type,
	Kind.union_type,
	.comptime_if,
	.comptime_for,
	.comptime_expression,
	.comptime_block,
	.match_expression,
	.match_body,
	.match_branch,
]!
