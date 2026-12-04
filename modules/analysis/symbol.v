module analysis

import modules.ast { DeclarationKind }
import modules.hir { DeclarationRole, Span }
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
	name      string
	kind      DeclarationKind
	role      DeclarationRole
	start     int
	end       int
	selection Span
	parent    int = -1
}

fn Symbol.declared(node syntax.Element, kind DeclarationKind,
	name ast.Name, scope SymbolScope) Symbol {
	method := kind == .method && name.syntax.kind == .declaration_name
	start := if method { name.last.start } else { name.start }
	direct := scope.direct && name.start == name.last.start
	spelling := name.borrowed_text()
	return Symbol{
		role:      DeclarationRole.of(node, spelling, direct)
		name:      spelling
		kind:      kind
		start:     node.start
		end:       node.end
		selection: Span{start, name.last.end}
		parent:    scope.parent
	}
}

@[params]
pub struct OutlineQuery {
pub:
	entries_only bool
}

fn (q OutlineQuery) visit[T](walk Walk, start int, control Control,
	mut output T) ! {
	root := SymbolScope{-1, true, walk}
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
		if q.entries_only && node.kind != .function_declaration { continue }
		parent := scopes[last].parent
		if !q.entries_only && SymbolScope.container(node.kind) {
			scopes << SymbolScope{parent, false, node.children()}
			continue
		}
		kind := if q.entries_only {
			DeclarationKind.function
		} else {
			DeclarationKind.of(node) or { continue }
		}
		first := count
		for name in ast.Children.new[ast.Name](node) {
			row := Symbol.declared(node, kind, name, scopes[last])
			if q.entries_only && row.role !in [.program, .test] { break }
			output.write(row)!
			count++
		}
		if count == first + 1 && kind in symbol_containers {
			scopes << SymbolScope{first, false, node.children()}
		}
	}
}

@[noinit]
pub struct Outline {
	query OutlineQuery
pub:
	items   []Symbol
	entries []int
}

pub fn (o Outline) at(offset int) ?Symbol {
	slot := partition_point(o.items, offset, fn (s Symbol, at int) bool {
		return s.selection.start < at
	})
	row := o.items[slot] or { return none }
	return if row.selection.start == offset { row } else { none }
}

fn (o Outline) write[T](mut output T) ! {
	for row in o.items { output.write(row)! }
}

fn (prior Outline) revise(previous &Tree, tree &Tree, control Control) !Outline {
	walk, end := tree.changed_children(previous)
	before_end := fn (row Symbol, limit int) bool { return row.start < limit }
	count := partition_point(prior.items, end, before_end)
	return prior.query.collect(walk, prior.items[..count], control)
}

pub fn Outline.read(tree &Tree, control Control) !Outline {
	return OutlineQuery{}.collect(tree.root().children(), [], control)
}

fn (q OutlineQuery) collect(walk Walk, prefix []Symbol,
	control Control) !Outline {
	count := if q.entries_only { 0 } else { walk.count(.nodes, control) }
	mut rows := SymbolRows{ cap: count + prefix.len }
	rows << prefix
	q.visit(walk, prefix.len, control, mut rows)!
	mut entries := []int{}
	for i, row in rows {
		if row.role in [.program, .test] { entries << i }
	}
	return Outline{q, rows, entries}
}

type SymbolRows = []Symbol

fn (mut r SymbolRows) write(row Symbol) ! {
	r << Symbol{ ...row, name: row.name.clone() }
}

struct SymbolScope {
	parent int
	direct bool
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
