module semantic

import modules.ast
import modules.hir { TypeId, TypeRefs }
import modules.syntax { Element, Tree }

pub struct TypeModel {
pub:
	root Element
}

pub fn (m TypeModel) verify(refs TypeRefs) int {
	expected := if function := ast.Function.cast(m.root) {
		m.parameters(function, refs)
		TypeRefs.lower(function)
	} else {
		typ := ast.TypeRef.cast(m.root) or { panic('missing type') }
		TypeRefs.lower(typ)
	}
	assert refs == expected
	origin := refs.origin(refs.root())
	boundary := m.root.lookup(.block) or { m.root }
	end := match boundary.kind {
		.block { boundary.start }
		else { boundary.end }
	}
	assert origin.start == m.root.start && origin.end == end
	mut slots := map[string]int{}
	for id in refs.ids() {
		slots[id.str()] = slots.len
	}
	mut pending := [refs.root()]
	mut seen := map[string]bool{}
	for pending.len > 0 {
		id := pending.pop()
		key := id.str()
		if key in seen {
			continue
		}
		seen[key] = true
		m.node(refs, id)
		for operand in refs.operands(id) {
			assert slots[operand.typ.str()] < slots[key]
			pending << operand.typ
		}
	}
	assert seen.len == slots.len
	m.names(refs)
	return seen.len
}

fn (m TypeModel) node(refs TypeRefs, id TypeId) {
	node := refs.get(id)
	span := refs.origin(id)
	assert span.start >= m.root.start
	assert span.start <= span.end && span.end <= m.root.end
	if node.kind in [
		.expression,
		.type_query,
		.structure,
		.union_shape,
	] {
		expected := m.root.tree.source[span.start..span.end]
		assert node.text == expected
	}
	mut returned := false
	for operand in refs.operands(id) {
		child := refs.origin(operand.typ)
		assert span.start <= child.start && child.end <= span.end
		signature := operand.role in [
			.owner_type,
			.receiver_type,
			.parameter_type,
			.return_type,
		]
		open := node.kind == .function && !returned
		assert !signature || open
		assert operand.role != .length || node.kind == .fixed_array
		returned = returned || operand.role == .return_type
	}
}

pub fn TypeModel.tree(tree &Tree) (int, int) {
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
			model := TypeModel{typ.syntax}
			nodes += model.verify(TypeRefs.lower(typ))
			roots++
			continue
		}
		stack << node.children()
	}
	return roots, nodes
}

fn (m TypeModel) parameters(function ast.Function, refs TypeRefs) {
	mut expected := 0
	for parameter in function.parameters() {
		mut names := 0
		for _ in parameter.names() {
			names++
		}
		expected += int_max(1, names)
	}
	mut actual := 0
	for operand in refs.operands(refs.root()) {
		actual += int(operand.role == .parameter_type)
	}
	assert actual == expected
}

pub fn TypeModel.signatures(tree &Tree) (int, int) {
	mut roots := 0
	mut nodes := 0
	for node in tree.walk() {
		function := ast.Function.cast(node) or { continue }
		model := TypeModel{node}
		nodes += model.verify(TypeRefs.lower(function))
		roots++
	}
	return roots, nodes
}

fn (m TypeModel) names(refs TypeRefs) {
	mut named := map[int]TypeId{}
	for id in refs.ids() {
		if refs.get(id).kind == .named {
			named[refs.origin(id).start] = id
		}
	}
	mut checked := m.owner_name(refs, named)
	for node in m.root.walk() {
		if node.kind !in [.named_type, .qualified_type] {
			continue
		}
		id := named[node.start] or { continue }
		span := refs.origin(id)
		if node.end != span.end {
			continue
		}
		m.name(node, id, refs)
		checked++
	}
	assert checked == named.len
	root := refs.origin(refs.root())
	assert refs.name_at(root.start - 1) == none
	assert refs.name_at(root.end) == none
}

fn (m TypeModel) name(node Element, id TypeId, refs TypeRefs) {
	mut last := node
	for child in node.children() {
		if child.kind == .token && !child.token.is_trivia() {
			last = child
		}
	}
	word := last.token == .identifier || last.token.is_keyword()
	for child in node.children() {
		if child.kind != .token || child.start == child.end {
			continue
		}
		expected := word && child.start == last.start
		at_start := refs.name_at(child.start)
		at_end := refs.name_at(child.end - 1)
		assert (at_start != none) == expected
		assert at_start == at_end
	}
	if !word {
		return
	}
	hit := refs.name_at(last.start) or { panic('missing type name') }
	assert hit.reference == id
	assert hit.selection.start == last.start
	assert hit.selection.end == last.end
}

fn (m TypeModel) owner_name(refs TypeRefs, named map[int]TypeId) int {
	if m.root.kind != .function_declaration {
		return 0
	}
	if m.root.lookup(.receiver) != none {
		return 0
	}
	declaration := m.root.lookup(.declaration_name) or { return 0 }
	mut tokens := declaration.children()
	owner := tokens.token() or { return 0 }
	dot := tokens.token() or { return 0 }
	member := tokens.token() or { return 0 }
	if owner.token != .identifier || dot.token != .dot {
		return 0
	}
	word := member.token == .identifier || member.token.is_keyword()
	if !word || tokens.token() != none {
		return 0
	}
	id := named[owner.start] or { panic('missing static owner type') }
	span := refs.origin(id)
	assert span.start == owner.start && span.end == owner.end
	m.name(owner, id, refs)
	return 1
}
