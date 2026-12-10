module ast

import modules.syntax { Element, Walk }

pub type BuildGuard = string

pub const unresolved_guard = BuildGuard('?')

struct ImportBranch {
	guard BuildGuard
mut:
	walk Walk
}

pub type ImportBranches = []ImportBranch

pub fn (mut b ImportBranches) bind(path ImportPath, guarded bool) BuildImport {
	name := path.text()
	if !guarded { return BuildImport{ path: name } }
	if b.len == 0 {
		root := path.syntax.tree.root()
		b << ImportBranch{ walk: root.children() }
	}
	for b.len > 0 {
		last := b.len - 1
		b[last].walk.skip_before(path.start)
		mut siblings := b[last].walk
		node := siblings.node() or {
			b.delete_last()
			continue
		}
		guard := b[last].guard
		if node.kind == .import_declaration && guard != '' {
			return BuildImport{name, guard}
		}
		if node.kind != .comptime_if { break }
		child := b[last].enclosing(node, path.start) or { break }
		b << child
	}
	return BuildImport{name, unresolved_guard}
}

fn (b ImportBranch) enclosing(node Element, offset int) ?ImportBranch {
	mut parts := node.children()
	test := parts.node()?
	mut body := parts.seek(.comptime_block)?
	mut code := []string{}
	if b.guard != '' { code << b.guard }
	if offset >= body.end {
		body = parts.node()?
		code << '!'
	}
	mut nodes := test.walk()
	for {
		part := nodes.node() or { break }
		if part.kind == .group_expression { continue }
		op := BuildGuard.instruction(part) or { unresolved_guard }
		code << op
		if op == unresolved_guard { break }
		if part.kind == .postfix_expression { nodes.skip_children(part) }
	}
	mut walk := body.children()
	if body.kind == .comptime_if { walk = Walk.single(body) }
	return ImportBranch{BuildGuard(code.join(' ')), walk}
}

fn BuildGuard.instruction(node Element) ?string {
	mut parts := node.children()
	token := parts.token()?
	if node.kind == .postfix_expression {
		if token.token != .question { return none }
		flag := node.children().only_node()?
		if flag.kind != .name { return none }
		mut name := flag.children()
		return name.token()?.borrowed_text() + '?'
	}
	valid := match node.kind {
		.binary_expression { token.token in [.logical_and, .logical_or] }
		.prefix_expression { token.token == .bang }
		.name, .literal { token.token.is_word() }
		else { false }
	}
	return if valid { token.borrowed_text() } else { none }
}
