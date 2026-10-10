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
	if symbol.kind != .local { return s.index.classify(symbol) }
	site := s.local(symbol) or { return .unknown }
	local := site.source.body.local(site.id)
	return local.kind.classify()
}

pub fn (i &Index) classify(symbol SymbolId) SymbolClass {
	return match symbol.kind {
		.parameter { .type_parameter }
		.declaration {
			item := i.item(symbol.owner) or { return .unknown }
			item.classify()
		}
		.local { .unknown }
	}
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
	class := match item.kind {
		.struct_declaration, .foreign_struct { SymbolClass.structure }
		.enum_declaration { .enumeration }
		.interface_declaration { .interface_type }
		.type_declaration, .union_declaration, .foreign_union { .type_name }
		.field_declaration, .embedded_type { .property }
		.enum_variant { .enum_member }
		.const_declaration { .constant }
		.global_binding { .variable }
		.interface_method { .method }
		.function_declaration, .foreign_function { SymbolClass.function }
		else { .unknown }
	}
	if class == .function && item.modifiers.has(.method) {
		return .method
	}
	return class
}
