module analysis

import modules.syntax { Element, Walk }
import strings

pub enum SymbolKind as u8 {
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

pub struct Symbol {
pub:
	name            string
	kind            SymbolKind
	start           int
	end             int
	selection_start int
	selection_end   int
	parent          int = -1
}

struct SymbolScope {
	parent int
mut:
	walk Walk
}

struct Symbols {
	source string
mut:
	items []Symbol
}

const declaration_kinds = {
	syntax.Kind.function_declaration:  SymbolKind.function
	syntax.Kind.foreign_function:      SymbolKind.function
	syntax.Kind.interface_method:      SymbolKind.method
	syntax.Kind.const_declaration:     SymbolKind.constant
	syntax.Kind.global_binding:        SymbolKind.global
	syntax.Kind.enum_variant:          SymbolKind.enum_member
	syntax.Kind.struct_declaration:    SymbolKind.structure
	syntax.Kind.foreign_struct:        SymbolKind.structure
	syntax.Kind.union_declaration:     SymbolKind.union_type
	syntax.Kind.foreign_union:         SymbolKind.union_type
	syntax.Kind.enum_declaration:      SymbolKind.enumeration
	syntax.Kind.interface_declaration: SymbolKind.interface_type
	syntax.Kind.type_declaration:      SymbolKind.type_alias
	syntax.Kind.field_declaration:     SymbolKind.field
}

const symbol_containers = [
	syntax.Kind.member_list,
	syntax.Kind.global_declaration,
	syntax.Kind.global_list,
	syntax.Kind.comptime_if,
	syntax.Kind.comptime_for,
	syntax.Kind.comptime_block,
	syntax.Kind.comptime_expression,
	syntax.Kind.match_expression,
	syntax.Kind.match_body,
	syntax.Kind.match_branch,
	syntax.Kind.struct_type,
	syntax.Kind.union_type,
	syntax.Kind.reference_type,
	syntax.Kind.option_type,
	syntax.Kind.result_type,
	syntax.Kind.modified_type,
	syntax.Kind.array_type,
	syntax.Kind.fixed_array_type,
]!

const symbol_owners = [
	SymbolKind.structure,
	SymbolKind.union_type,
	SymbolKind.enumeration,
	SymbolKind.interface_type,
	SymbolKind.type_alias,
	SymbolKind.field,
]!

pub fn (f &File) symbols() []Symbol {
	mut result := Symbols{ source: f.text.content }
	root := SymbolScope{-1, f.syntax.tree.root().children()}
	mut scopes := [root]
	for scopes.len > 0 {
		index := scopes.len - 1
		node := scopes[index].walk.next() or {
			scopes.delete_last()
			continue
		}
		parent := scopes[index].parent
		scope := result.scope(node, parent) or { continue }
		scopes << scope
	}
	return result.items
}

fn (mut s Symbols) scope(node Element, parent int) ?SymbolScope {
	if kind := declaration_kinds[node.kind] {
		before := s.items.len
		s.declaration(node, parent, kind)
		if kind !in symbol_owners || s.items.len != before + 1 {
			return none
		}
		return SymbolScope{before, node.children()}
	}
	if node.kind !in symbol_containers {
		return none
	}
	return SymbolScope{parent, node.children()}
}

fn (mut s Symbols) declaration(node Element, parent int, declared SymbolKind) {
	mut kind := declared
	mut children := node.children()
	for child in children {
		if child.kind == .receiver {
			kind = .method
			continue
		}
		if child.kind !in [.declaration_name, .operator_name] {
			continue
		}
		s.add(node, child, kind, parent)
	}
}

fn (mut s Symbols) add(node Element, name_node Element, kind SymbolKind,
	parent int) {
	mut tokens := name_node.children()
	mut start := name_node.end
	mut end := name_node.start
	mut width := 0
	for token in tokens {
		if token.kind != .token || token.token.is_trivia() {
			continue
		}
		start = int_min(start, token.start)
		end = token.end
		width += token.end - token.start
	}
	if start >= end {
		return
	}
	name := if width == end - start {
		s.source[start..end]
	} else {
		s.spelling(name_node, width)
	}
	s.items << Symbol{name, kind, node.start, node.end, start, end, parent}
}

fn (s &Symbols) spelling(node Element, width int) string {
	mut name := strings.new_builder(width)
	mut tokens := node.children()
	for token in tokens {
		if token.kind != .token || token.token.is_trivia() {
			continue
		}
		for offset in token.start .. token.end {
			name.write_u8(s.source[offset])
		}
	}
	return name.str()
}
