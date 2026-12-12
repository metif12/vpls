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

struct ArgumentSlots {
mut:
	count  int
	record ?int
	filled bool
}

pub fn (c Invocation) allows_shorthand() bool {
	mut operands := c.arguments
	mut input := operands.node() or { return true }
	if operands.node() != none { return false }
	for input.kind in [.group_expression, .argument] {
		input = input.children().only_node() or { return false }
	}
	return input.kind !in [.function_expression, .lambda_expression]
}

fn (mut slots ArgumentSlots) claim(node Element) ?Argument {
	if node.kind == .missing { return none }
	if node.kind == .token {
		if node.token != .comma { return none }
		filled := slots.filled
		slots.filled = false
		if filled { return none }
	} else {
		slots.filled = true
	}
	if node.kind == .field_initializer {
		if record := slots.record { return Argument{record, node} }
		slots.record = slots.count
	}
	slot := slots.count
	slots.count++
	return Argument{slot, node}
}

pub struct Arguments {
	ArgumentSlots
mut:
	nodes Walk
}

pub fn (c Invocation) inputs() Arguments {
	return Arguments{ nodes: c.arguments }
}

pub struct Argument {
pub:
	slot  int
	value Element
}

pub fn (mut args Arguments) next() ?Argument {
	for {
		node := args.nodes.next()?
		if arg := args.claim(node) { return arg }
	}
	return none
}

@[noinit]
pub struct Call {
	Invocation
	ArgumentSlots
	entry ?Element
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
	mut slots := ArgumentSlots{}
	mut active := 0
	mut entry := ?Element(none)
	for child in call.arguments {
		if child.start > offset { break }
		if child.kind == .token && child.end > offset { continue }
		if child.token == .right_paren { return none }
		if arg := slots.claim(child) {
			active = arg.slot
			entry = child
		}
		if child.token != .comma { continue }
		entry = none
		if slots.record != ?int(active) { active = slots.count }
	}
	return Call{call, slots, entry, active}
}
