module hir

import modules.ast { Children, Function, NominalHead, StaticMethod }
import modules.lexer { Identifier }
import modules.syntax { Element }

@[noinit]
pub struct TypeHint {
pub:
	name      string @[required]
	qualifier string
	shape     TypeShape = nominal_shape
}

pub fn TypeHint.named(spelling string) ?TypeHint {
	name := Identifier.unescape(spelling)
	if name.starts_with('$') {
		return none
	}
	dot := name.index_u8(`.`)
	if dot == 0 {
		return none
	}
	qualifier := name.substr_unsafe(0, int_max(0, dot))
	member := Identifier.unescape(name.substr_unsafe(dot + 1, name.len))
	if member.len == 0 || member.contains('.') {
		return none
	}
	return TypeHint{ name: member, qualifier: qualifier }
}

fn TypeHint.lower(node Element) ?&TypeHint {
	match node.kind {
		.field_declaration, .function_declaration, .sum_variant {}
		.interface_method, .type_declaration, .embedded_type {}
		else { return none }
	}
	inner := Children.new[ast.TypeRef](node).only()?
	typ := ShapedType.lower(inner, .nominal)?
	restricted := node.kind in [.type_declaration, .embedded_type]
	generic := typ.head.arguments != none
	if restricted && (generic || TypeLayer.fallible in typ.shape.layers) {
		return none
	}
	hint := TypeHint.from(typ)?
	if hint.qualifier == '' && is_builtin_type(hint.name) {
		return none
	}
	return &hint
}

fn TypeHint.from(typ ShapedType) ?TypeHint {
	head := typ.head
	root := Identifier.unescape(head.path.root.text())
	parts := head.path.members
	if parts.len == 0 { return TypeHint{ name: root, shape: typ.shape } }
	if parts.len != 1 { return none }
	name := Identifier.unescape(parts[0].text())
	return TypeHint{name, root, typ.shape}
}

pub fn is_builtin_type(name string) bool {
	return match name {
		'bool', 'byte', 'char', 'rune', 'string' { true }
		'int', 'i8', 'i16', 'i32', 'i64', 'isize' { true }
		'uint', 'u8', 'u16', 'u32', 'u64', 'usize' { true }
		'f32', 'f64', 'void', 'nil', 'none' { true }
		'voidptr', 'charptr', 'byteptr' { true }
		else { false }
	}
}

pub enum TypeLayer as u8 {
	nominal
	reference
	array
	fixed_array
	map
	optional
	fallible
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
	mut children := Children.new[ast.TypeRef](node.syntax)
	if layer == .map {
		children.next()?
	}
	inner := children.only()?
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

@[noinit]
pub struct TypeShape {
	layers     []TypeLayer @[required]
	cursor     int
	references int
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

pub enum MethodKind as u8 {
	instance
	static_function
	parameterized
}

@[noinit]
pub struct MethodHint {
pub:
	receiver TypeHint   @[required]
	kind     MethodKind @[required]
}

fn MethodHint.lower(node Element, direct ?StaticMethod) ?&MethodHint {
	if method := direct {
		name := Identifier.unescape(method.owner.text())
		receiver := TypeHint{ name: name }
		return &MethodHint{receiver, .static_function}
	}
	function := Function.cast(node)?
	receiver := function.receiver()?
	typ := ShapedType.lower(receiver.typ()?, .nominal)?
	if typ.shape.dereferenced().head() != .nominal {
		return none
	}
	kind := if typ.head.arguments == none {
		MethodKind.instance
	} else {
		MethodKind.parameterized
	}
	return &MethodHint{TypeHint.from(typ)?, kind}
}
