module hir

import modules.ast
import modules.syntax { Element, Kind, Walk }
import strings

struct TypeFrame {
	node Element
	role TypeRole
	base int
mut:
	walk Walk
}

struct TypeLowering {
mut:
	nodes   []TypeRef
	edges   []TypeOperand
	origins []Span
	pending []TypeOperand
}

pub fn TypeRefs.lower(typ ast.TypeRef) TypeRefs {
	mut lowering := TypeLowering{}
	node := typ.syntax
	mut stack := [TypeFrame{node, .operand, 0, node.children()}]
	for stack.len > 0 {
		lowering.advance(mut stack)
	}
	return TypeRefs{lowering.nodes, lowering.edges, lowering.origins}
}

fn (mut l TypeLowering) advance(mut stack []TypeFrame) {
	mut frame := stack.pop()
	if frame.node.kind in [.struct_type, .union_type, .typeof_type] {
		l.finish(frame)
		return
	}
	child := frame.walk.next() or {
		l.finish(frame)
		return
	}
	stack << frame
	descend := match child.kind {
		.token { false }
		.lifetime, .parameter_name { return }
		.parameter_list, .parameter, .missing, .error { true }
		else { ast.TypeRef.cast(child) != none }
	}
	if descend {
		role := frame.child_role(child.kind)
		next := TypeFrame{child, role, l.pending.len, child.children()}
		stack << next
		return
	}
	if frame.node.kind == .fixed_array_type {
		l.array_length(child)
	}
}

fn (mut l TypeLowering) array_length(node Element) {
	kind := match true {
		node.kind != .token { TypeKind.expression }
		node.token == .range { .inferred_length }
		else { return }
	}
	text := if kind == .expression { node.text() } else { '' }
	l.append(node, kind, text, .length, l.pending.len)
}

fn (f TypeFrame) child_role(kind Kind) TypeRole {
	if kind in [.missing, .error] {
		return .recovery
	}
	return match f.node.kind {
		.function_type { .return_type }
		.parameter_list { .parameter_type }
		else { .operand }
	}
}

fn (mut l TypeLowering) finish(frame TypeFrame) {
	node := frame.node
	if node.kind == .parameter_list {
		return
	}
	kind := TypeKind.from(node.kind)
	text := TypeLowering.text(node)
	if node.kind != .parameter || text.len > 0 {
		l.append(node, kind, text, frame.role, frame.base)
		return
	}
	for index in frame.base .. l.pending.len {
		typ := l.pending[index].typ
		l.pending[index] = TypeOperand{typ, frame.role}
	}
}

fn (mut l TypeLowering) append(node Element, kind TypeKind,
	text string, role TypeRole, base int) {
	start := l.edges.len
	for index in base .. l.pending.len {
		l.edges << l.pending[index]
	}
	l.pending.trim(base)
	id := TypeId{l.nodes.len}
	typ := TypeRef{start, l.edges.len, kind, text}
	l.nodes << TypeRef{ ...typ }
	l.origins << Span{node.start, node.end}
	l.pending << TypeOperand{id, role}
}

fn TypeLowering.text(node Element) string {
	if node.kind in [.struct_type, .union_type, .typeof_type] {
		return node.text()
	}
	if node.kind !in [
		.named_type,
		.qualified_type,
		.reference_type,
		.modified_type,
		.lifetime_type,
		.parameter,
	] {
		return ''
	}
	source := if node.kind == .lifetime_type {
		node.lookup(.lifetime) or { return '' }
	} else {
		node
	}
	mut start := source.end
	mut end := source.start
	mut width := 0
	mut children := source.children()
	for child in children {
		if child.kind != .token || child.token.is_trivia() {
			continue
		}
		start = int_min(start, child.start)
		end = child.end
		width += child.end - child.start
	}
	if width == 0 {
		return ''
	}
	if width == end - start {
		return source.tree.source[start..end]
	}
	mut text := strings.new_builder(width)
	children = source.children()
	for child in children {
		if child.kind != .token || child.token.is_trivia() {
			continue
		}
		for offset in child.start .. child.end {
			text.write_u8(node.tree.source[offset])
		}
	}
	return text.str()
}
