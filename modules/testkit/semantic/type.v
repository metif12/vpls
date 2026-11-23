module semantic

import modules.ast
import modules.hir { TypeRefs }
import modules.syntax { Element, Tree }

pub struct TypeModel {
pub:
	root Element
}

pub fn (m TypeModel) verify(refs TypeRefs) int {
	mut selections := map[int]int{}
	mut previous := m.root.start
	for slot, site in refs.sites {
		selection := site.selection
		assert selection.start >= previous
		assert selection.start < selection.end
		assert selection.end <= m.root.end
		selections[selection.start] = slot
		previous = selection.end
	}
	mut seen := 0
	for token in m.root.walk() {
		if token.kind != .token { continue }
		slot := selections[token.start] or { continue }
		assert token.token.is_word()
		assert refs.sites[slot].selection.end == token.end
		assert refs.sites[slot].id.ends_with(token.text())
		seen++
	}
	assert seen == refs.sites.len
	return seen
}

pub fn TypeModel.tree(tree &Tree) (int, int) {
	mut roots := 0
	mut names := 0
	mut stack := [tree.root().children()]
	for stack.len > 0 {
		mut walk := stack.pop()
		node := walk.next() or { continue }
		stack << walk
		if node.kind == .token { continue }
		if typ := ast.TypeRef.cast(node) {
			model := TypeModel{typ.syntax}
			names += model.verify(TypeRefs.lower(typ))
			roots++
			continue
		}
		stack << node.children()
	}
	return roots, names
}

pub fn TypeModel.signatures(tree &Tree) (int, int) {
	mut roots := 0
	mut names := 0
	for node in tree.walk() {
		function := ast.Function.cast(node) or { continue }
		model := TypeModel{node}
		names += model.verify(TypeRefs.lower(function))
		roots++
	}
	return roots, names
}
