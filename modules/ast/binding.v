module ast

import modules.lexer
import modules.syntax { Element, Kind, Walk }
import strings

const binding_kinds = [
	Kind.name,
	.parameter_name,
	.lambda_parameter,
	.closure_binding,
]!

@[noinit]
pub struct Binding {
pub:
	token   Element @[required]
	mutable bool
}

pub fn Binding.cast(node Element) ?Binding {
	mut name := node
	if node.kind == .guard_binding { name = node.lookup(.name)? }
	if name.kind !in binding_kinds { return none }
	mut word := name
	mut mutable := false
	mut complete := false
	for token in name.children() {
		if !token.is_significant_token() { continue }
		if complete { return none }
		first := word.kind != .token
		if first && !mutable && token.token == .kw_mut {
			mutable = true
			continue
		}
		word = token
		complete = !first || word.token !in [.kw_shared, .kw_atomic]
	}
	if !word.token.is_binding_name() { return none }
	return Binding{word, mutable || node.kind == .guard_binding}
}

pub struct Bindings {
mut:
	walk    Walk
	mutable bool
}

pub fn Binding.names(node Element) Bindings {
	walk := match node.kind {
		.expression_list, .guard_bindings, .lambda_parameters {
			node.children()
		}
		else { Walk.single(node) }
	}
	return Bindings{ walk: walk }
}

pub fn (mut b Bindings) next() ?Binding {
	for {
		child := b.walk.next()?
		if child.token == .kw_mut { b.mutable = true }
		if child.kind == .token { continue }
		mutable := b.mutable
		b.mutable = false
		binding := Binding.cast(child) or { continue }
		return Binding{binding.token, mutable || binding.mutable}
	}
	return none
}

@[noinit]
pub struct VariantPattern {
pub:
	callee  Element
	binding Binding
	block   Element
}

pub fn VariantPattern.cast(branch Element) ?VariantPattern {
	list := branch.lookup(.match_patterns)?
	pattern := list.children().only_node()?
	call := pattern.lookup(.call_expression)?
	mut children := call.children()
	callee := children.node()?
	if callee.kind != .member_expression { return none }
	arg := children.only_node()?
	mutable := arg.kind == .argument && arg.after(.kw_mut) != none
	name := if mutable { arg.children().only_node()? } else { arg }
	binding := Binding.cast(name)?
	payload := Binding{binding.token, mutable}
	return VariantPattern{callee, payload, branch.lookup(.block)?}
}

pub struct NamedField {
pub:
	name  Element
	value Element
}

pub fn NamedField.cast(node Element) ?NamedField {
	if node.kind != .field_initializer { return none }
	mut parts := node.children()
	name := parts.token()?
	if !name.token.is_word() || parts.token()?.token != .colon { return none }
	return NamedField{name, parts.only_node()?}
}

@[noinit]
pub struct Initializer {
pub:
	names  Bindings @[required]
	values Walk     @[required]
}

pub fn Initializer.cast(node Element) ?Initializer {
	expected := match node.kind {
		.local_declaration, .guard_expression { lexer.Kind.declare }
		.iterator_clause { lexer.Kind.kw_in }
		else { return none }
	}
	mut values := node.children()
	names := values.node()?
	operator := values.token()?
	if operator.token != expected {
		return none
	}
	mut bindings := Binding.names(names)
	bindings.mutable = node.after(.kw_mut) != none
	return Initializer{bindings, values}
}

pub fn (i Initializer) value() ?Element {
	mut names := i.names
	names.next()?
	if names.next() != none { return none }
	mut node := i.values.only_node()?
	for node.kind == .expression_list {
		node = node.children().only_node()?
	}
	return node
}

pub fn (initializer Initializer) receive() ?Binding {
	mut values := initializer.values
	receive := values.node()?
	if receive.kind != .prefix_expression {
		return none
	}
	mut operands := receive.children()
	if operands.token()?.token != .arrow {
		return none
	}
	channel := operands.node()?
	if channel.kind in [.missing, .error] {
		return none
	}
	mut names := initializer.names
	return names.next()
}

@[noinit]
pub struct Name {
	width int
pub:
	syntax Element
	start  int
	last   lexer.Token
}

pub fn Name.cast(node Element) ?Name {
	match node.kind {
		.declaration_name, .operator_name, .parameter_name {}
		else { return none }
	}
	return Name.spelling(node)
}

pub fn Name.embedded(node Element) ?Element {
	if node.kind != .embedded_type {
		return none
	}
	mut typ := Children.new[TypeRef](node).first()?
	for typ.syntax.kind == .reference_type {
		typ = Children.new[TypeRef](typ.syntax).first()?
	}
	head := NominalHead.cast(typ.syntax)?
	return head.path.terminal()
}

pub fn Name.spelling(node Element) ?Name {
	mut tokens := node.children()
	if node.kind == .token { tokens = Walk.single(node) }
	first := tokens.token()?
	mut last := first
	mut width := first.end - first.start
	for {
		token := tokens.token() or { break }
		width += token.end - token.start
		last = token
	}
	tail := lexer.Token{last.token, last.start, last.end}
	return Name{width, node, first.start, tail}
}

pub fn (n Name) text() string {
	source := n.syntax.tree.source
	if n.width == n.last.end - n.start {
		return source[n.start..n.last.end]
	}
	mut name := strings.new_builder(n.width)
	for token in n.syntax.children() {
		if !token.is_significant_token() { continue }
		name.write_string(token.borrowed_text())
	}
	return name.str()
}

pub fn (n Name) borrowed_text() string {
	if n.width != n.last.end - n.start {
		return n.text()
	}
	return n.syntax.tree.source.substr_unsafe(n.start, n.last.end)
}

@[noinit]
pub struct NamePath {
pub:
	root    Element @[required]
	members []Element
}

pub fn NamePath.cast(node Element) ?NamePath {
	match node.kind {
		.name, .named_type, .qualified_type {}
		.member_expression {}
		else { return none }
	}
	mut root := node
	mut members := []Element{}
	mut word := true
	for token in node.walk() {
		if !token.is_significant_token() { continue }
		if !word && token.token != .dot { return none }
		if word && !token.token.is_word() { return none }
		if word && root.kind == .token { members << token }
		if root.kind != .token { root = token }
		word = !word
	}
	if word || !root.token.is_binding_name() { return none }
	return NamePath{root, members}
}

pub fn (p NamePath) terminal() Element {
	return p.members[p.members.len - 1] or { p.root }
}

@[noinit]
pub struct NominalHead {
pub:
	path      NamePath @[required]
	arguments ?Walk
}

pub fn NominalHead.cast(node Element) ?NominalHead {
	if node.kind !in [.generic_type, .bracket_application, .index_expression] {
		return NominalHead{ path: NamePath.cast(node)? }
	}
	mut children := node.children()
	path := NamePath.cast(children.node()?)?
	return NominalHead{path, children}
}

@[noinit]
pub struct MatchInputs {
pub:
	subject  Element @[required]
	patterns Walk    @[required]
}

pub fn MatchInputs.cast(node Element) ?MatchInputs {
	mut parts := node.children()
	left := parts.node()?
	if node.kind == .match_expression {
		return MatchInputs{left, parts.seek(.match_body)?.children()}
	}
	if node.kind != .binary_expression { return none }
	mut op := parts.token()?.token
	if op == .bang { op = parts.token()?.token }
	right := parts.node()?
	if op == .kw_in && right.kind == .array_literal {
		return MatchInputs{left, right.children()}
	}
	if op !in [.equal, .not_equal] { return none }
	if Selector.shorthand(right) != none {
		return MatchInputs{left, Walk.single(right)}
	}
	Selector.shorthand(left)?
	return MatchInputs{right, Walk.single(left)}
}

@[noinit]
pub struct Selector {
pub:
	receiver ?Element
	dot      int
	site     Element @[required]
}

pub fn Selector.cast(node Element) ?Selector {
	if node.kind != .member_expression { return none }
	mut parts := node.children()
	first := parts.part()?
	qualified := first.kind != .token
	dot := if qualified { parts.part()? } else { first }
	if dot.token != .dot { return none }
	name := parts.part()?
	if parts.part() != none { return none }
	receiver := if qualified { ?Element(first) } else { none }
	if name.kind == .missing { return Selector{receiver, dot.start, dot} }
	if name.kind != .token || !name.token.is_word() { return none }
	return Selector{receiver, dot.start, name}
}

pub fn (s Selector) name() ?Element {
	return if s.site.token == .dot { none } else { s.site }
}

pub fn Selector.implicit(node Element) ?Element {
	mut value := node
	for value.kind in [.expression_list, .group_expression, .match_pattern] {
		value = value.children().only_node()?
	}
	return Selector.shorthand(value)
}

fn Selector.shorthand(node Element) ?Element {
	selector := Selector.cast(node)?
	return if selector.receiver == none { selector.site } else { none }
}
