module hir

pub enum SymbolClass as u8 {
	unknown
	type_name
	structure
	enumeration
	interface_type
	type_parameter
	parameter
	variable
	property
	enum_member
	function
	method
	constant
}

pub fn (s &FileSource) classify(symbol SymbolId) SymbolClass {
	if symbol.kind == .parameter {
		return .type_parameter
	}
	if symbol.kind == .declaration {
		item := s.index.item(symbol.owner) or { return .unknown }
		return item.classify()
	}
	body := s.body(symbol.owner) or { return .unknown }
	local := body.body.locals[symbol.slot] or { return .unknown }
	return local.kind.classify()
}

fn (kind LocalKind) classify() SymbolClass {
	return match kind {
		.parameter, .receiver { .parameter }
		.type_parameter { .type_parameter }
		.type_name { .type_name }
		.variable, .iterator, .receive, .reflection { .variable }
		.guard, .capture, .implicit { .variable }
	}
}

fn (item Item) classify() SymbolClass {
	return match item.kind {
		.struct_declaration, .foreign_struct { .structure }
		.enum_declaration { .enumeration }
		.interface_declaration { .interface_type }
		.type_declaration, .union_declaration, .foreign_union { .type_name }
		.field_declaration, .embedded_type { .property }
		.enum_variant { .enum_member }
		.const_declaration { .constant }
		.global_binding { .variable }
		.interface_method { .method }
		.function_declaration, .foreign_function {
			if item.modifiers.has(.method) { .method } else { .function }
		}
		else { .unknown }
	}
}
