module ast

import modules.syntax { Element, Kind }

pub enum DeclarationKind as u8 {
	function
	method
	structure
	union_type
	enumeration
	interface_type
	type_alias
	field
	enum_member
	constant
	global
}

@[noinit]
pub struct Declaration {
pub:
	syntax Element
	kind   DeclarationKind
}

pub fn Declaration.cast(node Element) ?Declaration {
	kind := DeclarationKind.from(node.kind)?
	instance := node.lookup(.receiver) != none
	qualified := StaticMethod.cast(node) != none
	method := kind == .function && (instance || qualified)
	return Declaration{node, if method { .method } else { kind }}
}

pub fn (d Declaration) names() Children[Name] {
	return Children.new[Name](d.syntax)
}

pub fn DeclarationKind.from(kind Kind) ?DeclarationKind {
	return match kind {
		.interface_method { DeclarationKind.method }
		.function_declaration, .foreign_function { .function }
		.struct_declaration, .foreign_struct { .structure }
		.union_declaration, .foreign_union { .union_type }
		.enum_declaration { .enumeration }
		.interface_declaration { .interface_type }
		.type_declaration { .type_alias }
		.field_declaration { .field }
		.enum_variant { .enum_member }
		.const_declaration { .constant }
		.global_binding { .global }
		else { return none }
	}
}
