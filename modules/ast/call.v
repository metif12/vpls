module ast

import modules.syntax { Element, Tree }

@[noinit]
pub struct Call {
pub:
	callee   Element
	argument int
}

pub fn (c Call) name() ?Element {
	mut node := c.callee
	for node.kind in [.group_expression, .bracket_application] {
		mut children := node.children()
		node = children.node()?
	}
	if member := MemberAccess.cast(node) {
		return member.name
	}
	if node.kind != .name {
		return none
	}
	mut tokens := node.children()
	return tokens.token()
}

pub fn Call.at(tree &Tree, offset int) ?Call {
	if offset < 0 || offset > tree.source.len {
		return none
	}
	mut result := ?Call(none)
	mut nodes := tree.root().children()
	for {
		node := nodes.next() or { return result }
		if node.start >= offset { return result }
		if node.end < offset { continue }
		if call := Call.inside(node, offset) {
			result = call
		}
		closure := node.kind in [.function_expression, .lambda_expression]
		if closure && offset < node.end { result = none }
		if node.kind != .token && node.end > node.start {
			nodes = node.children()
		}
	}
}

fn Call.inside(node Element, offset int) ?Call {
	if node.kind != .call_expression { return none }
	mut children := node.children()
	callee := children.node()?
	opening := children.token()?
	if opening.token != .left_paren || offset < opening.end {
		return none
	}
	mut argument, mut positional := 0, 0
	mut fields := false
	for child in children {
		if child.start > offset { break }
		fields = fields || child.kind == .field_initializer
		if fields { argument = int_max(argument, positional) }
		value := child.kind !in [.token, .missing]
		positional += int(value && !fields)
		if child.kind != .token { continue }
		closed := child.token == .right_paren && offset > child.start
		if closed { return none }
		separator := child.token == .comma && child.end <= offset
		argument += int(!fields && separator)
	}
	return Call{callee, argument}
}
