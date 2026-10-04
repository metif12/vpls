module hir

import modules.ast { NominalHead }

pub enum TypeLayer as u8 {
	nominal
	reference
	array
	fixed_array
	map
	optional
	fallible
}

@[noinit]
pub struct TypeShape {
	layers     []TypeLayer @[required]
	cursor     int
	references int
}

pub const nominal_shape = TypeShape{ layers: []TypeLayer{} }

struct ShapedType {
	head  NominalHead
	shape TypeShape
}

fn ShapedType.lower(typ ast.TypeRef, outer TypeLayer) ?ShapedType {
	mut node := typ
	mut layers := []TypeLayer{}
	if outer != .nominal {
		layers << outer
	}
	for {
		node = TypeLayer.peel(node, mut layers) or { break }
	}
	head := NominalHead.cast(node.syntax)?
	return ShapedType{head, TypeShape{ layers: layers }}
}

fn TypeLayer.peel(node ast.TypeRef, mut layers []TypeLayer) ?ast.TypeRef {
	layer := match node.syntax.kind {
		.reference_type { TypeLayer.reference }
		.array_type { TypeLayer.array }
		.fixed_array_type { TypeLayer.fixed_array }
		.map_type { TypeLayer.map }
		.option_type { TypeLayer.optional }
		.result_type { TypeLayer.fallible }
		.parenthesized_type { TypeLayer.nominal }
		else { return none }
	}
	mut children := node.children()
	if layer == .map {
		children.next()?
	}
	inner := children.next()?
	if children.next() != none {
		return none
	}
	if layer == .nominal {
		return inner
	}
	layers << layer
	mut tokens := node.syntax.children()
	if layer == .reference && tokens.token()?.token == .logical_and {
		layers << layer
	}
	return inner
}

pub fn (s TypeShape) head() TypeLayer {
	if s.references > 0 {
		return .reference
	}
	return s.layers[s.cursor] or { TypeLayer.nominal }
}

fn (s TypeShape) inner() TypeShape {
	if s.references > 0 {
		return TypeShape{ ...s, references: s.references - 1 }
	}
	return TypeShape{ ...s, cursor: s.cursor + 1 }
}

pub fn (s TypeShape) dereferenced() TypeShape {
	mut shape := TypeShape{ ...s, references: 0 }
	for shape.head() == .reference {
		shape = shape.inner()
	}
	return shape
}

fn (s TypeShape) element() ?TypeShape {
	mut shape := s
	reference := shape.head() == .reference
	if reference {
		shape = shape.inner()
	}
	if shape.head() in [.array, .fixed_array, .map] {
		return shape.inner()
	}
	return if reference { shape } else { none }
}

pub fn (s TypeShape) project(use ValueUse) ?TypeShape {
	if use == .address {
		return TypeShape{ ...s, references: s.references + 1 }
	}
	if use in [.index, .application, .checked_index] {
		return s.element()
	}
	head := s.head()
	valid := match use {
		.dereference { head == .reference }
		.option { head == .optional }
		.result { head == .fallible }
		.unwrap { head in [.optional, .fallible] }
		else { false }
	}
	return if valid { s.inner() } else { none }
}

struct TypeAnnotation {
	reference ReferenceId
	shape     TypeShape
}

pub fn (b &Body) annotation(id ReferenceId) TypeShape {
	mut start := 0
	mut end := b.annotations.len
	for start < end {
		middle := start + (end - start) / 2
		past := b.annotations[middle].reference.index < id.index
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	if start == b.annotations.len {
		return nominal_shape
	}
	entry := b.annotations[start]
	return if entry.reference == id { entry.shape } else { nominal_shape }
}
