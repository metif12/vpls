module hir

import modules.ast { KeyValue, Selector }
import modules.lexer { Identifier }
import modules.syntax { Element, Walk }

pub struct EnumMembers {
pub:
	owner TypeName
	names []string
}

pub type ConstantHead = EnumMembers | Literal | TypeHint

pub struct ConstantType {
pub:
	head  ConstantHead
	shape TypeShape
}

struct ConstantElements {
mut:
	path  []Walk
	shape []TypeLayer
}

fn (mut c ConstantElements) leaf(value Element, infer bool) ?Element {
	mut node := value
	for {
		if node.kind == .map_entry {
			node = KeyValue.read(node, .map_entry)?.value
			continue
		}
		if node.kind == .group_expression {
			node = node.children().only_node()?
			continue
		}
		list := Collection.read(node) or { break }
		size := list.shape()?
		if infer {
			c.shape << size
		} else {
			expected := c.shape[c.path.len] or { return none }
			if !size.matches(expected)? { return none }
		}
		mut items := list.items
		node = items.node()?
		c.path << items
	}
	return if c.path.len == c.shape.len { node } else { none }
}

fn (mut c ConstantElements) sibling() ?Element {
	for c.path.len > 0 {
		depth := c.path.len - 1
		if node := c.path[depth].node() { return node }
		c.path.delete_last()
	}
	return none
}

fn ConstantType.read(declaration Element) ?&ConstantType {
	mut values := declaration.after(.assign)?
	mut tree := ConstantElements{}
	first := tree.leaf(values.only_node()?, true)?
	shape := TypeShape.from(tree.shape)
	head := if literal := Literal.from(first) {
		tree.uniform(literal)?
	} else if selector := Selector.cast(first) {
		ConstantHead(tree.members(selector)?)
	} else {
		shaped := ShapedType.constructed(first)?
		tree.uniform(TypeHint.from(shaped)?)?
	}
	return &ConstantType{head, shape}
}

fn (mut c ConstantElements) uniform[T](first T) ?ConstantHead {
	for {
		value := c.sibling() or { break }
		leaf := c.leaf(value, false)?
		$if T is Literal {
			if Literal.from(leaf)? != first { return none }
		} $else {
			if !first.matches_constructor(leaf) { return none }
		}
	}
	return ConstantHead(first)
}

fn (expected TypeHint) matches_constructor(node Element) bool {
	shaped := ShapedType.constructed(node) or { return false }
	hint := TypeHint.from(shaped) or { return false }
	if hint != expected || hint.shape.depth() == none { return false }
	return hint.arguments.terms.all(it.shape.depth() != none)
}

fn (mut c ConstantElements) members(first Selector) ?EnumMembers {
	owner := TypeName.nominal(first.receiver?)?
	mut names := map[string]bool{}
	mut member := first
	for {
		name := member.name()?.borrowed_text()
		names[Identifier.unescape(name)] = true
		value := c.sibling() or { break }
		member = Selector.cast(c.leaf(value, false)?)?
		qualifier := member.receiver or { continue }
		if TypeName.nominal(qualifier)? != owner { return none }
	}
	mut distinct := names.keys()
	distinct.sort()
	return EnumMembers{owner, distinct}
}
