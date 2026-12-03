module ast

import modules.syntax { Element, Walk }

@[noinit]
pub struct Invocation {
	open int
pub:
	callee    Element
	arguments Walk
}

pub fn Invocation.cast(node Element) ?Invocation {
	if node.kind != .call_expression { return none }
	mut children := node.children()
	callee := children.node()?
	open := children.token()?
	if open.token != .left_paren { return none }
	return Invocation{open.end, callee, children}
}

pub fn (c Invocation) name() ?Element {
	mut node := c.callee
	for node.kind in [.group_expression, .bracket_application] {
		mut children := node.children()
		node = children.node()?
	}
	if member := Selector.cast(node) {
		if member.receiver == none { return none }
		return member.name()
	}
	if node.kind != .name {
		return none
	}
	mut tokens := node.children()
	return tokens.token()
}

pub struct PositionalArguments {
mut:
	walk Walk
	slot int
}

pub fn PositionalArguments.from(children Walk) PositionalArguments {
	return PositionalArguments{ walk: children }
}

pub fn (args PositionalArguments) contextual() bool {
	mut rest := args
	for {
		arg := rest.next() or { return rest.named() != none }
		if Selector.implicit(arg.value) != none { return true }
	}
	return false
}

pub struct Argument {
pub:
	slot  int
	value Element
}

pub fn (mut args PositionalArguments) next() ?Argument {
	mut start := args.walk
	mut child := args.walk.next()?
	for child.kind == .token {
		if child.token == .comma { args.slot++ }
		start = args.walk
		child = args.walk.next()?
	}
	if child.kind == .field_initializer {
		args.walk = start
		return none
	}
	return Argument{args.slot, child}
}

pub fn (args PositionalArguments) named() ?Walk {
	mut tail := args.walk
	if tail.node()?.kind != .field_initializer { return none }
	return args.walk
}

@[noinit]
pub struct Call {
	Invocation
pub:
	argument int
}

pub fn Call.at(root Element, offset int) ?Call {
	if offset < root.start || offset > root.end {
		return none
	}
	mut result := ?Call(none)
	mut nodes := root.children()
	for {
		node := nodes.enclosing(offset - 1, offset) or { return result }
		if call := Call.inside(node, offset) {
			result = call
		}
		closure := node.kind in [.function_expression, .lambda_expression]
		if closure && offset < node.end { result = none }
	}
}

fn Call.inside(node Element, offset int) ?Call {
	call := Invocation.cast(node)?
	if offset < call.open { return none }
	mut argument, mut positional := 0, 0
	mut fields := false
	for child in call.arguments {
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
	return Call{call, argument}
}
