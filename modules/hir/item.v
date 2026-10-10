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

pub fn (s Span) contains(other Span) bool {
	if other.start < s.start || other.start >= s.end { return false }
	return other.end <= s.end
}

fn (s Span) shifted(delta int) Span {
	return Span{s.start + delta, s.end + delta}
}

pub struct Origin {
pub:
	range         Span
	names         []Span
	signature     Span
	documentation Span
	parameters    []Span
}

@[noinit]
pub struct Surface {
pub:
	items   []Item
	origins []Origin
	imports map[int]Import
	types   map[int]TypeHint
	methods map[int]MethodHint
}

fn (s &Surface) same_semantics(other &Surface) bool {
	if s.items != other.items { return false }
	if s.imports != other.imports { return false }
	return s.types == other.types && s.methods == other.methods
}

const item_kinds = [
	Kind.module_declaration,
	Kind.import_declaration,
	Kind.directive,
	Kind.function_declaration,
	Kind.foreign_function,
	Kind.interface_method,
	Kind.struct_declaration,
	Kind.union_declaration,
	Kind.foreign_struct,
	Kind.foreign_union,
	Kind.enum_declaration,
	Kind.interface_declaration,
	Kind.type_declaration,
	Kind.field_declaration,
	Kind.enum_variant,
	Kind.const_declaration,
	Kind.global_binding,
	Kind.global_declaration,
	Kind.global_list,
	Kind.member_list,
	Kind.member_section,
	Kind.embedded_type,
	Kind.struct_type,
	Kind.union_type,
	Kind.comptime_if,
	Kind.comptime_for,
	Kind.comptime_expression,
	Kind.comptime_block,
	Kind.match_expression,
	Kind.match_body,
	Kind.match_branch,
]!
