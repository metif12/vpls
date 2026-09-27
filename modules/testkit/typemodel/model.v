module typemodel

import modules.ast
import modules.hir { TypeId, TypeRefs }
import modules.syntax { Tree }

pub struct Model {
pub:
	root ast.TypeRef
}

pub fn (m Model) verify(refs TypeRefs) int {
	assert refs == TypeRefs.lower(m.root)
	root := refs.origin(refs.root())
	assert root.start == m.root.syntax.start
	assert root.end == m.root.syntax.end
	mut pending := [refs.root()]
	mut seen := map[string]bool{}
	for pending.len > 0 {
		id := pending.pop()
		key := id.str()
		assert key !in seen
		seen[key] = true
		m.node(refs, id)
		for operand in refs.operands(id) {
			pending << operand.typ
		}
	}
	return seen.len
}

fn (m Model) node(refs TypeRefs, id TypeId) {
	node := refs.get(id)
	span := refs.origin(id)
	root := m.root.syntax
	assert span.start >= root.start
	assert span.start <= span.end && span.end <= root.end
	if node.kind in [
		.expression,
		.type_query,
		.structure,
		.union_shape,
	] {
		expected := root.tree.source[span.start..span.end]
		assert node.text == expected
	}
	mut returned := false
	for operand in refs.operands(id) {
		child := refs.origin(operand.typ)
		assert span.start <= child.start && child.end <= span.end
		signature := operand.role in [.parameter_type, .return_type]
		open := node.kind == .function && !returned
		assert !signature || open
		assert operand.role != .length || node.kind == .fixed_array
		returned = returned || operand.role == .return_type
	}
}

pub fn Model.tree(tree &Tree) (int, int) {
	mut roots := 0
	mut nodes := 0
	mut stack := [tree.root().children()]
	for stack.len > 0 {
		mut walk := stack.pop()
		node := walk.next() or { continue }
		stack << walk
		if node.kind == .token {
			continue
		}
		if typ := ast.TypeRef.cast(node) {
			model := Model{typ}
			nodes += model.verify(TypeRefs.lower(typ))
			roots++
			continue
		}
		stack << node.children()
	}
	return roots, nodes
}
