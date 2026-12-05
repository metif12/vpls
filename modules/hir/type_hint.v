module hir

import modules.ast { Children, Function, NominalHead, Passing, StaticMethod }
import modules.lexer { Identifier }
import strings
import modules.syntax { Element, Walk }

@[noinit]
pub struct TypeName {
pub:
	name      string @[required]
	qualifier string
	shape     TypeShape = nominal_shape
}

pub struct TypeHint {
	TypeName
pub:
	arguments &TypeArguments = no_arguments
}

pub struct TypeArgument {
	TypeName
pub:
	arity int
}

pub struct TypeArguments {
pub:
	terms []TypeArgument
	arity int
}

const no_arguments = &TypeArguments{}

struct ArgumentList {
	parent int
	walk   Walk
}

struct TypeBuilder {
mut:
	terms []TypeArgument
	lists []ArgumentList
}

fn TypeArguments.alternatives(node Element) ?&TypeArguments {
	if node.kind != .type_declaration { return none }
	sum := node.lookup(.sum_type)?
	choices := TypeArguments.read(sum.children())?
	return &choices
}

fn TypeArguments.read(arguments Walk) ?TypeArguments {
	mut builder := TypeBuilder{}
	arity := builder.group(arguments)?
	for i := 0; i < builder.lists.len; i++ {
		list := builder.lists[i]
		count := builder.group(list.walk)?
		head := builder.terms[list.parent].TypeName
		builder.terms[list.parent] = TypeArgument{head, count}
	}
	return TypeArguments{builder.terms, arity}
}

fn (mut b TypeBuilder) group(arguments Walk) ?int {
	start := b.terms.len
	mut walk := arguments
	for {
		node := walk.node() or { break }
		typ := ShapedType.argument(node)?
		name := TypeName.from(typ)?
		slot := b.terms.len
		b.terms << TypeArgument{name, 0}
		children := typ.head.arguments or { continue }
		b.lists << ArgumentList{slot, children}
	}
	if start == b.terms.len { return none }
	return b.terms.len - start
}

pub fn TypeName.named(spelling string) ?TypeName {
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
	return TypeName{ name: member, qualifier: qualifier }
}

struct TypeTemplates {
mut:
	hints map[string]&TypeHint
}

fn (mut t TypeTemplates) declaration(node Element) ?&TypeHint {
	match node.kind {
		.field_declaration, .function_declaration, .sum_variant {}
		.interface_method, .type_declaration, .embedded_type {}
		else { return none }
	}
	inner := Children.new[ast.TypeRef](node).only()?
	hint := t.template(inner)?
	restricted := node.kind in [.type_declaration, .embedded_type]
	if !restricted { return hint }
	applied := node.kind == .embedded_type && hint.arguments.arity > 0
	container := hint.shape.head() in [.array, .fixed_array, .map]
	if applied && !container { return none }
	if TypeLayer.fallible in hint.shape.layers.items { return none }
	return hint
}

fn (mut t TypeTemplates) template(typ ast.TypeRef) ?&TypeHint {
	key := typ.syntax.borrowed_text()
	if known := t.hints[key] { return known }
	shaped := ShapedType.lower(typ, .nominal)?
	hint := TypeHint.from(shaped)?
	t.hints[key] = &hint
	return &hint
}

fn TypeHint.from(typ ShapedType) ?TypeHint {
	name := TypeName.from(typ)?
	walk := typ.head.arguments or { return TypeHint{ TypeName: name } }
	args := TypeArguments.read(walk)?
	return TypeHint{name, &args}
}

pub fn TypeHint.reference(body &Body, id ReferenceId) ?TypeHint {
	ref := body.reference(id)
	if ref.kind != .type_name { return none }
	alias := if ref.unqualified() {
		''
	} else {
		body.reference(ref.qualifier(body)?).name
	}
	name := TypeName{ name: ref.identifier(), qualifier: alias }
	args := body.applications.get(id) or { return TypeHint{ TypeName: name } }
	if args.arity == 0 { return none }
	return TypeHint{name, &args}
}

pub fn (a TypeHint) == (b TypeHint) bool {
	if a.TypeName != b.TypeName { return false }
	if voidptr(a.arguments) == voidptr(b.arguments) { return true }
	return *a.arguments == *b.arguments
}

fn TypeName.from(typ ShapedType) ?TypeName {
	head := typ.head
	root := Identifier.unescape(head.path.root.text())
	parts := head.path.members
	if parts.len == 0 { return TypeName{ name: root, shape: typ.shape } }
	if parts.len != 1 { return none }
	name := Identifier.unescape(parts[0].text())
	return TypeName{name, root, typ.shape}
}

pub enum ReturnForm as u8 {
	unverified
	procedure
	typed
	fallible_void
	optional_void
}

fn ReturnForm.from(node Element) ReturnForm {
	view := Children.new[ast.TypeRef](node).only() or { return .procedure }
	mut result := view.syntax
	form := match result.kind {
		.result_type { ReturnForm.fallible_void }
		.option_type { ReturnForm.optional_void }
		else { ReturnForm.procedure }
	}
	if form != .procedure {
		inner := Children.new[ast.TypeRef](result).first() or { return form }
		if form == .optional_void { return .typed }
		result = inner.syntax
	}
	if result.kind != .named_type { return .typed }
	mut tokens := result.children()
	name := tokens.token() or { return .unverified }
	return if name.matches('void') { form } else { .typed }
}

pub struct Formal {
pub:
	typ     ?&TypeHint
	passing Passing
}

struct DeclarationParameters {
	generics ?&TypeParameters
mut:
	formals []Formal
	sites   []ParameterSite
}

fn (mut t TypeTemplates) signature(node Element, base int,
	mut origins []Span) DeclarationParameters {
	first := origins.len
	generics := t.parameters(node, mut origins)
	if generics == none { origins.trim(first) }
	mut params := DeclarationParameters{ generics: generics }
	function := Function.cast(node) or { return params }
	for parameter in function.parameters() {
		params.add(parameter, base, mut t)
	}
	return params
}

fn (mut f DeclarationParameters) add(parameter ast.Parameter, base int,
	mut types TypeTemplates) {
	node := parameter.syntax
	group := parameter.group()
	typ := if view := group.typ { types.template(view) } else { none }
	formal := Formal{typ, group.passing}
	whole := Span{node.start - base, node.trimmed_end() - base}
	mut names := node.children()
	for _ in 0 .. group.arity {
		name := if child := names.seek(.parameter_name) {
			Span{child.start - base, child.trimmed_end() - base}
		} else {
			Span{whole.start, whole.start}
		}
		label := if group.arity == 1 { whole } else { name }
		f.sites << ParameterSite{label, name}
		f.formals << formal
	}
}

pub enum TypeClass as u8 {
	opaque
	boolean
	text
	integer
	floating
	character
	aggregate
}

pub fn TypeClass.builtin(name string) ?TypeClass {
	return match name {
		'bool' { TypeClass.boolean }
		'string' { .text }
		'byte', 'char', 'rune' { .character }
		'int', 'i8', 'i16', 'i32', 'i64', 'isize' { .integer }
		'uint', 'u8', 'u16', 'u32', 'u64', 'usize' { .integer }
		'f32', 'f64' { .floating }
		'void', 'nil', 'none', 'voidptr', 'charptr', 'byteptr' { .opaque }
		else { none }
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

fn (layer TypeLayer) prefix() ?string {
	return match layer {
		.reference { '&' }
		.array { '[]' }
		.optional { '?' }
		.fallible { '!' }
		else { return none }
	}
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

struct TypeLayers {
	items []TypeLayer
}

@[noinit]
pub struct TypeShape {
	layers     &TypeLayers @[required]
	cursor     int
	references int
}

pub fn (s TypeShape) head() TypeLayer {
	if s.references > 0 {
		return .reference
	}
	return s.layers.items[s.cursor] or { TypeLayer.nominal }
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
	if use == .iteration {
		shape := s.dereferenced()
		if shape.head() !in [.map, .array, .fixed_array] { return none }
		return shape.inner()
	}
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

pub fn (s TypeShape) label(name string) ?string {
	if s.head() == .nominal { return name }
	mut text := strings.new_builder(name.len)
	mut shape := s
	for shape.head() != .nominal {
		text.write_string(shape.head().prefix()?)
		shape = shape.inner()
	}
	text.write_string(name)
	return text.str()
}

pub struct ShapeMatch {
pub:
	remainder TypeShape
	known     bool
}

pub fn (s TypeShape) strip(prefix TypeShape) ?ShapeMatch {
	mut pattern := prefix
	mut actual := s
	mut known := true
	for pattern.head() != .nominal {
		layer := pattern.head()
		if layer != actual.head() { return none }
		known = known && layer !in [.map, .fixed_array]
		pattern = pattern.inner()
		actual = actual.inner()
	}
	return ShapeMatch{actual, known}
}

pub fn (outer TypeShape) wrapping(inner TypeShape) TypeShape {
	if outer.head() == .nominal { return inner }
	if inner.head() == .nominal { return outer }
	mut layers := outer.layers.items[outer.cursor..].clone()
	for _ in 0 .. inner.references { layers << TypeLayer.reference }
	layers << inner.layers.items[inner.cursor..]
	storage := &TypeLayers{layers}
	return TypeShape{ layers: storage, references: outer.references }
}

pub const nominal_shape = TypeShape{ layers: &TypeLayers{} }

pub const map_shape = TypeShape{ layers: &TypeLayers{[TypeLayer.map]} }

pub const array_shape = TypeShape{ layers: &TypeLayers{[TypeLayer.array]} }

pub const reference_shape = TypeShape{ ...nominal_shape, references: 1 }

fn TypeShape.from(layers []TypeLayer) TypeShape {
	if layers.len == 0 { return nominal_shape }
	return TypeShape{ layers: &TypeLayers{layers} }
}

pub fn (s TypeShape) == (other TypeShape) bool {
	if s.cursor != other.cursor { return false }
	if s.references != other.references { return false }
	if voidptr(s.layers) == voidptr(other.layers) { return true }
	return s.layers.items == other.layers.items
}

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
	return ShapedType{head, TypeShape.from(layers)}
}

fn ShapedType.argument(argument Element) ?ShapedType {
	mut node := argument
	mut shape := nominal_shape
	for node.kind == .prefix_expression {
		mut parts := node.children()
		if parts.token()?.token != .ampersand { return none }
		shape = shape.project(.address)?
		node = parts.only_node()?
	}
	if typ := ast.TypeRef.cast(node) {
		inner := ShapedType.lower(typ, .nominal)?
		return ShapedType{inner.head, shape.wrapping(inner.shape)}
	}
	head := NominalHead.cast(node)?
	return ShapedType{head, shape}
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
	passing  Passing
}

fn MethodHint.lower(node Element, direct ?StaticMethod) ?&MethodHint {
	if method := direct {
		name := Identifier.unescape(method.owner.text())
		receiver := TypeHint{ TypeName: TypeName{ name: name } }
		return &MethodHint{receiver, .static_function, .value}
	}
	function := Function.cast(node)?
	receiver := function.receiver()?
	group := receiver.group()
	typ := ShapedType.lower(group.typ?, .nominal)?
	kind := if typ.head.arguments == none {
		MethodKind.instance
	} else {
		MethodKind.parameterized
	}
	return &MethodHint{TypeHint.from(typ)?, kind, group.passing}
}
