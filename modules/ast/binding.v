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
	token Element @[required]
}

pub fn Binding.cast(node Element) ?Binding {
	mut name := node
	if node.kind == .guard_binding { name = node.lookup(.name)? }
	if name.kind !in binding_kinds { return none }
	mut last := name
	for token in name.children() {
		if !token.is_significant_token() { continue }
		valid := match token.token {
			.kw_mut { last.kind != .token }
			.kw_shared, .kw_atomic { last.token in [.eof, .kw_mut] }
			.identifier { last.token != .identifier }
			else { false }
		}
		if !valid { return none }
		last = token
	}
	return if last.token == .identifier { Binding{last} } else { none }
}

pub fn Binding.names(node Element) Children[Binding] {
	walk := match node.kind {
		.expression_list, .guard_bindings, .lambda_parameters {
			node.children()
		}
		else { Walk.single(node) }
	}
	return Children[Binding]{walk}
}

@[noinit]
pub struct Initializer {
pub:
	names  Element @[required]
	values Walk    @[required]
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
	return Initializer{names, values}
}

pub fn (i Initializer) value() ?Element {
	Binding.names(i.names).only()?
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
	return Binding.cast(initializer.names)
}

@[noinit]
pub struct Name {
	width int
pub:
	syntax Element
	start  int
	end    int
}

pub fn Name.cast(node Element) ?Name {
	match node.kind {
		.declaration_name, .operator_name, .parameter_name {}
		else { return none }
	}
	name, _ := Name.spelling(node)?
	return name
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
	parts := head.path.members
	return parts[parts.len - 1] or { head.path.root }
}

pub fn Name.spelling(node Element) ?(Name, Element) {
	if node.kind == .token {
		return Name{node.end - node.start, node, node.start, node.end}, node
	}
	mut start, mut width := -1, 0
	mut last := node
	for token in node.children() {
		if !token.is_significant_token() { continue }
		if start < 0 { start = token.start }
		width += token.end - token.start
		last = token
	}
	if start < 0 { return none }
	return Name{width, node, start, last.end}, last
}

pub fn (n Name) text() string {
	source := n.syntax.tree.source
	if n.width == n.end - n.start {
		return source[n.start..n.end]
	}
	mut name := strings.new_builder(n.width)
	for token in n.syntax.children() {
		if !token.is_significant_token() { continue }
		name.write_string(token.borrowed_text())
	}
	return name.str()
}

pub fn (n Name) borrowed_text() string {
	if n.width != n.end - n.start {
		return n.text()
	}
	return n.syntax.tree.source.substr_unsafe(n.start, n.end)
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
	if word || root.token != .identifier { return none }
	return NamePath{root, members}
}

@[noinit]
pub struct NominalHead {
pub:
	path      NamePath @[required]
	arguments ?Walk
}

pub fn NominalHead.cast(node Element) ?NominalHead {
	if node.kind !in [.generic_type, .bracket_application] {
		return NominalHead{ path: NamePath.cast(node)? }
	}
	mut children := node.children()
	path := NamePath.cast(children.node()?)?
	return NominalHead{path, children}
}

@[noinit]
pub struct MemberAccess {
pub:
	receiver Element @[required]
	name     Element @[required]
}

pub fn MemberAccess.cast(node Element) ?MemberAccess {
	if node.kind != .member_expression {
		return none
	}
	mut parts := [node, node, node]!
	mut count := 0
	for child in node.children() {
		trivia := child.kind == .token && child.token.is_trivia()
		if trivia { continue }
		if count == parts.len { return none }
		parts[count] = child
		count++
	}
	if count != parts.len || parts[0].kind == .token { return none }
	if parts[1].token != .dot || !parts[2].token.is_word() { return none }
	return MemberAccess{parts[0], parts[2]}
}
