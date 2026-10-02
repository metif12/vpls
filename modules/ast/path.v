module ast

import modules.syntax { Element, Walk }

@[noinit]
pub struct NamePath {
pub:
	root Element @[required]
	tail Walk    @[required]
}

pub fn NamePath.cast(node Element) ?NamePath {
	match node.kind {
		.name, .named_type, .qualified_type {}
		.member_expression {}
		else { return none }
	}
	mut parts := node.walk()
	root := parts.token()?
	if root.token != .identifier {
		return none
	}
	tail := parts
	for {
		dot := parts.token() or { break }
		if dot.token != .dot {
			return none
		}
		name := parts.token()?
		if name.token != .identifier && !name.token.is_keyword() {
			return none
		}
	}
	return NamePath{root, tail}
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

pub fn (t TypeRef) nominal() ?NominalHead {
	mut node := t.syntax
	for node.kind in [.reference_type, .parenthesized_type] {
		mut children := Children.new[TypeRef](node)
		node = children.next()?.syntax
		if children.next() != none {
			return none
		}
	}
	return NominalHead.cast(node)
}

@[noinit]
pub struct FieldLabel {
pub:
	token Element @[required]
}

pub fn FieldLabel.cast(node Element) ?FieldLabel {
	if node.kind != .field_initializer {
		return none
	}
	mut parts := node.children()
	name := parts.token()?
	if name.token != .identifier && !name.token.is_keyword() {
		return none
	}
	if parts.token()?.token != .colon {
		return none
	}
	return FieldLabel{name}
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
	mut children := node.children()
	receiver := children.node()?
	if children.token()?.token != .dot {
		return none
	}
	name := children.token()?
	if name.token != .identifier && !name.token.is_keyword() {
		return none
	}
	if children.token() != none {
		return none
	}
	return MemberAccess{receiver, name}
}
