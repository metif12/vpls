module hir

import modules.syntax { Kind }

pub enum TypeKind as u8 {
	unknown
	named
	application
	reference
	optional
	fallible
	modified
	variadic
	lifetime
	array
	fixed_array
	map
	channel
	thread
	parenthesized
	function
	type_query
	structure
	union_shape
	sum
	expression
	inferred_length
}

fn TypeKind.from(kind Kind) TypeKind {
	return match kind {
		.named_type, .qualified_type { .named }
		.generic_type { .application }
		.reference_type { .reference }
		.option_type { .optional }
		.result_type { .fallible }
		.modified_type { .modified }
		.variadic_type { .variadic }
		.lifetime_type { .lifetime }
		.array_type { .array }
		.fixed_array_type { .fixed_array }
		.map_type { .map }
		.channel_type { .channel }
		.thread_type { .thread }
		.parenthesized_type { .parenthesized }
		.function_type, .function_declaration { .function }
		.foreign_function { .function }
		.function_expression, .interface_method { .function }
		.typeof_type { .type_query }
		.struct_type { .structure }
		.union_type { .union_shape }
		.sum_type { .sum }
		else { .unknown }
	}
}

pub enum TypeRole as u8 {
	operand
	owner_type
	receiver_type
	parameter_type
	return_type
	length
	recovery
}

@[noinit]
pub struct TypeId {
	index int
}

pub fn (a TypeId) < (b TypeId) bool {
	return a.index < b.index
}

@[noinit]
pub struct TypeIds {
	end int
mut:
	index int
}

pub fn (mut t TypeIds) next() ?TypeId {
	if t.index >= t.end {
		return none
	}
	id := TypeId{t.index}
	t.index++
	return id
}

pub struct TypeOperand {
pub:
	typ  TypeId
	role TypeRole
}

@[noinit]
pub struct TypeOperands {
	edges []TypeOperand
	end   int
mut:
	index int
}

pub fn (mut t TypeOperands) next() ?TypeOperand {
	if t.index >= t.end {
		return none
	}
	operand := t.edges[t.index]
	t.index++
	return operand
}

@[noinit]
pub struct TypeRef {
	start int
	end   int
pub:
	kind TypeKind
	text string
}

@[noinit]
pub struct TypeRefs {
	nodes   []TypeRef
	edges   []TypeOperand
	origins []Span
pub:
	names []TypeName
}

pub fn (t &TypeRefs) root() TypeId {
	return TypeId{t.nodes.len - 1}
}

pub fn (t &TypeRefs) ids() TypeIds {
	return TypeIds{ end: t.nodes.len }
}

pub fn (t &TypeRefs) get(id TypeId) TypeRef {
	return t.nodes[id.index]
}

pub fn (t &TypeRefs) operands(id TypeId) TypeOperands {
	node := t.nodes[id.index]
	return TypeOperands{t.edges, node.end, node.start}
}

pub fn (t &TypeRefs) origin(id TypeId) Span {
	return t.origins[id.index]
}

fn (t &TypeRefs) same_facts(other &TypeRefs) bool {
	same_nodes := t.nodes.data == other.nodes.data
	same_edges := t.edges.data == other.edges.data
	return same_nodes && same_edges
}
