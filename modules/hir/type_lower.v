module hir

import modules.ast { Children, StaticMethod }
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
	names   []TypeName
	pending []TypeOperand
}

pub fn TypeRefs.lower[T](view T) TypeRefs {
	$if T !is ast.TypeRef && T !is ast.Function {
		$compile_error('expected ast.TypeRef or ast.Function')
	}
	node := view.syntax
	mut lowering := TypeLowering{}
	if method := StaticMethod.cast(node) {
		frame := TypeFrame{
			node: method.owner
			role: .owner_type
			walk: Walk.empty(node.tree)
		}
		lowering.append(frame, .named, method.owner.text())
	}
	mut stack := [TypeFrame{node, .operand, 0, node.children()}]
	for stack.len > 0 {
		lowering.advance(mut stack)
	}
	return TypeRefs{
		nodes:   lowering.nodes
		edges:   lowering.edges
		origins: lowering.origins
		names:   lowering.names
	}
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
		.receiver, .declaration_parameters { true }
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
	frame := TypeFrame{node, .length, l.pending.len, node.children()}
	l.append(frame, kind, text)
}

fn (f TypeFrame) child_role(kind Kind) TypeRole {
	if kind in [.missing, .error] {
		return .recovery
	}
	return match f.node.kind {
		.function_type { .return_type }
		.function_declaration, .function_expression { .return_type }
		.foreign_function, .interface_method { .return_type }
		.receiver { .receiver_type }
		.parameter_list, .declaration_parameters { .parameter_type }
		else { .operand }
	}
}

fn (mut l TypeLowering) finish(frame TypeFrame) {
	node := frame.node
	if node.kind in [.parameter_list, .declaration_parameters, .receiver] {
		return
	}
	text := TypeLowering.text(node)
	if node.kind == .parameter {
		l.parameter(frame, text)
		return
	}
	kind := TypeKind.from(node.kind)
	l.append(frame, kind, text)
}

fn (mut l TypeLowering) parameter(frame TypeFrame, text string) {
	wrapper := match true {
		text.len > 0 { ?TypeKind(.modified) }
		l.pending.len == frame.base { ?TypeKind(.unknown) }
		else { none }
	}
	if kind := wrapper {
		l.append(frame, kind, text)
	}
	mut arity := 0
	for _ in Children.new[ast.Name](frame.node) {
		arity++
	}
	end := l.pending.len
	for index in frame.base .. end {
		previous := l.pending[index]
		if previous.role == .recovery && end - frame.base > 1 {
			continue
		}
		operand := TypeOperand{previous.typ, frame.role}
		l.pending[index] = operand
		for _ in 1 .. arity {
			l.pending << operand
		}
	}
}

fn (mut l TypeLowering) append(frame &TypeFrame, kind TypeKind, text string) {
	start := l.edges.len
	for index in frame.base .. l.pending.len {
		l.edges << l.pending[index]
	}
	l.pending.trim(frame.base)
	id := TypeId{l.nodes.len}
	typ := TypeRef{start, l.edges.len, kind, text}
	l.nodes << TypeRef{ ...typ }
	boundary := match kind {
		.function { frame.node.lookup(.block) or { frame.node } }
		else { frame.node }
	}
	end := match boundary.kind {
		.block { boundary.start }
		else { boundary.end }
	}
	l.origins << Span{frame.node.start, end}
	l.pending << TypeOperand{id, frame.role}
	if kind == .named {
		name := TypeName.lower(frame.node, id) or { return }
		l.names << name
	}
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
		if node.kind == .parameter && child.token == .comma {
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
		if node.kind == .parameter && child.token == .comma {
			continue
		}
		for offset in child.start .. child.end {
			text.write_u8(node.tree.source[offset])
		}
	}
	return text.str()
}
