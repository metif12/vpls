module analysis

import modules.ast { DeclarationKind }
import modules.syntax { Kind, Tree, Walk }
import modules.sequence { partition_point }
import modules.task { Control }

const symbol_containers = [
	DeclarationKind.structure,
	.union_type,
	.field,
	.enumeration,
	.interface_type,
	.type_alias,
	.sum_type,
]!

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

fn Symbol.declared(node syntax.Element, kind DeclarationKind,
	name ast.Name, parent int) Symbol {
	method := kind == .method && name.syntax.kind == .declaration_name
	return Symbol{
		name:            name.borrowed_text()
		kind:            kind
		start:           node.start
		end:             node.end
		selection_start: if method { name.last.start } else { name.start }
		selection_end:   name.last.end
		parent:          parent
	}
}

fn Symbol.visit[T](walk Walk, start int, control Control, mut output T) ! {
	root := SymbolScope{-1, walk}
	mut scopes := [root]
	mut count, mut steps := start, 0
	for scopes.len > 0 {
		if control.checkpoint(steps) {
			return error('request cancelled')
		}
		steps++
		last := scopes.len - 1
		node := scopes[last].walk.node() or {
			scopes.delete_last()
			continue
		}
		parent := scopes[last].parent
		if SymbolScope.container(node.kind) {
			scopes << SymbolScope{parent, node.children()}
			continue
		}
		kind := DeclarationKind.of(node) or { continue }
		first := count
		for name in ast.Children.new[ast.Name](node) {
			row := Symbol.declared(node, kind, name, parent)
			output.write(row)!
			count++
		}
		if count == first + 1 && kind in symbol_containers {
			scopes << SymbolScope{first, node.children()}
		}
	}
}

@[noinit]
pub struct Outline {
pub:
	items []Symbol
}

fn (o Outline) write[T](mut output T) ! {
	for row in o.items { output.write(row)! }
}

fn (prior Outline) revise(previous &Tree, tree &Tree, control Control) !Outline {
	walk, end := tree.changed_children(previous)
	before_end := fn (row Symbol, limit int) bool { return row.start < limit }
	count := partition_point(prior.items, end, before_end)
	return Outline.collect(walk, prior.items[..count], control)
}

pub fn Outline.read(tree &Tree, control Control) !Outline {
	return Outline.collect(tree.root().children(), [], control)
}

fn Outline.collect(walk Walk, prefix []Symbol, control Control) !Outline {
	count := prefix.len + walk.count(.nodes, control)
	mut rows := SymbolRows{ cap: count }
	rows << prefix
	Symbol.visit(walk, prefix.len, control, mut rows)!
	return Outline{rows}
}

type SymbolRows = []Symbol

fn (mut r SymbolRows) write(row Symbol) ! {
	r << Symbol{ ...row, name: row.name.clone() }
}

struct SymbolScope {
	parent int
mut:
	walk Walk
}

fn SymbolScope.container(kind Kind) bool {
	return match kind {
		.struct_type, .union_type, .member_list { true }
		.global_declaration, .global_list, .named_variants { true }
		.comptime_if, .comptime_for { true }
		.comptime_block, .comptime_expression { true }
		.match_expression, .match_body, .match_branch { true }
		.reference_type, .option_type, .result_type { true }
		.modified_type, .array_type, .fixed_array_type { true }
		else { false }
	}
}
