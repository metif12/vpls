module analysis

import modules.ast { Declaration, DeclarationKind }
import modules.syntax { Element, Walk }

pub struct Symbol {
pub:
	name            string
	kind            DeclarationKind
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

const symbol_containers = [
	syntax.Kind.union_type,
	.member_list,
	.global_declaration,
	.global_list,
	.comptime_if,
	.comptime_for,
	.comptime_block,
	.comptime_expression,
	.match_expression,
	.match_body,
	.match_branch,
	.struct_type,
	.reference_type,
	.option_type,
	.result_type,
	.modified_type,
	.array_type,
	.fixed_array_type,
]!

const symbol_owners = [
	DeclarationKind.union_type,
	.structure,
	.enumeration,
	.interface_type,
	.type_alias,
	.field,
]!

pub fn (f &File) symbols() []Symbol {
	mut items := []Symbol{}
	root := SymbolScope{-1, f.syntax.tree.root().children()}
	mut scopes := [root]
	for scopes.len > 0 {
		mut scope := scopes.pop()
		node := scope.walk.next() or { continue }
		scopes << scope
		next := SymbolScope.from(node, scope.parent, mut items) or { continue }
		scopes << next
	}
	return items
}

fn SymbolScope.from(node Element, parent int, mut items []Symbol) ?SymbolScope {
	if node.kind in symbol_containers {
		return SymbolScope{parent, node.children()}
	}
	declaration := Declaration.cast(node)?
	before := items.len
	kind := declaration.kind
	start, end := node.start, node.end
	mut names := declaration.names()
	for name in names {
		text := name.text()
		items << Symbol{text, kind, start, end, name.start, name.end, parent}
	}
	if kind !in symbol_owners || items.len != before + 1 {
		return none
	}
	return SymbolScope{before, node.children()}
}
