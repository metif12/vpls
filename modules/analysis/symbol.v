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

fn (row Symbol) shifted(bytes int, slots int) Symbol {
	parent := if row.parent < 0 { row.parent } else { row.parent + slots }
	return Symbol{
		...row
		start:     row.start + bytes
		end:       row.end + bytes
		selection: row.selection.shift(bytes)
		parent:    parent
	}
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

fn (s SymbolScope) declared(node syntax.Element, name ast.Name,
	kind DeclarationKind) Symbol {
	method := kind == .method && name.syntax.kind == .declaration_name
	start := if method { name.last.start } else { name.start }
	direct := s.direct && name.start == name.last.start
	spelling := name.borrowed_text()
	return Symbol{
		role:      DeclarationRole.of(node, spelling, direct)
		name:      spelling
		kind:      kind
		start:     node.start
		end:       node.line_end()
		selection: Span{start, name.last.end}
		parent:    s.parent
	}
}

pub enum OutlineMode {
	full
	entries
}

struct SymbolScan {
	Control
	mode     OutlineMode
	revision u64
}

fn (q SymbolScan) visit[T](walk Walk, start int, mut output T) ! {
	root := SymbolScope{-1, true, walk}
	mut scopes := [root]
	mut count, mut steps := start, 0
	entries := q.mode == .entries
	for scopes.len > 0 {
		q.poll(steps)!
		steps++
		last := scopes.len - 1
		node := scopes[last].walk.node() or {
			scopes.delete_last()
			continue
		}
		if entries && node.kind != .function_declaration { continue }
		parent := scopes[last].parent
		if !entries && SymbolScope.container(node.kind) {
			scopes << SymbolScope{parent, false, node.children()}
			continue
		}
		mut kind := DeclarationKind.function
		if !entries { kind = DeclarationKind.of(node) or { continue } }
		first := count
		for name in ast.Children.new[ast.Name](node) {
			row := scopes[last].declared(node, name, kind)
			if entries && row.role !in [.program, .test] { break }
			output.write(row)!
			count++
		}
		if count == first + 1 && kind in symbol_containers {
			scopes << SymbolScope{first, false, node.children()}
		}
	}
}

fn (q SymbolScan) revise(old Outline, before &Tree, tree &Tree) !Outline {
	if old.mode != q.mode { return q.collect(tree) }
	if before.root().module_name() != tree.root().module_name() {
		return q.collect(tree)
	}
	change := tree.revision(before)
	earlier := fn (row Symbol, at int) bool { return row.start < at }
	first := partition_point(old.items, change.start, earlier)
	last := partition_point(old.items, change.before, earlier)
	mut patch := SymbolRows{}
	q.visit(change.nodes, first, mut patch)!
	shift := change.after - change.before
	stable := shift == 0 || last == old.items.len
	if stable && old.items[first..last] == patch {
		if change.start >= old.end { return old }
		prefix := before.source.substr_unsafe(change.start, old.end)
		current := tree.source.substr_unsafe(change.start, old.end)
		if current == prefix { return old }
		return Outline{ ...old, revision: q.revision }
	}
	delta := first + patch.len - last
	mut rows := SymbolRows{ cap: old.items.len + delta }
	rows << old.items[..first]
	rows << patch
	for slot, row in old.items[last..] {
		q.poll(slot)!
		rows << row.shifted(shift, delta)
	}
	return rows.finish(q)
}

fn (q SymbolScan) collect(tree &Tree) !Outline {
	walk := tree.root().children()
	mut rows := SymbolRows{}
	if q.mode == .full { rows.ensure_cap(walk.count_nodes(q.Control)) }
	q.visit(walk, 0, mut rows)!
	return rows.finish(q)
}

@[noinit]
pub struct Outline {
	mode OutlineMode
	end  int
pub:
	revision u64
	items    []Symbol
	entries  []int
}

pub fn (o Outline) at(offset int) ?Symbol {
	slot := partition_point(o.items, offset, fn (row Symbol, at int) bool {
		return row.selection.start < at
	})
	row := o.items[slot] or { return none }
	return if row.selection.start == offset { row } else { none }
}

fn (o Outline) write[T](mut output T) ! {
	for row in o.items { output.write(row)! }
}

pub fn Outline.read(tree &Tree, control Control) !Outline {
	return SymbolScan{ Control: control }.collect(tree)
}

type SymbolRows = []Symbol

fn (mut r SymbolRows) write(row Symbol) ! {
	r << Symbol{ ...row, name: row.name.clone() }
}

fn (rows SymbolRows) finish(scan SymbolScan) Outline {
	mut end := 0
	mut entries := []int{}
	for i, row in rows {
		end = int_max(end, row.end)
		if row.role in [.program, .test] { entries << i }
	}
	return Outline{scan.mode, end, scan.revision, rows, entries}
}
