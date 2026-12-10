module parser

import modules.task { Control }
import modules.text
import modules.lexer { Kind, Lexed }
import modules.syntax { Element, Tree, Walk }

struct Reparse {
	previous &Parse
	source   string
	change   Change
	control  Control
mut:
	buffer &ParseBuffer
}

fn (mut p Reparse) reparse() ?&Tree {
	mut walk := p.previous.tree.root().children()
	mut prior := ?EditAnchor(none)
	mut region := walk
	mut node := walk.next()?
	for node.kind == .token || node.end < p.change.start {
		if node.kind != .token { prior = EditAnchor{region, .stable_tail} }
		region = walk
		node = walk.next() or { return prior?.replace(mut p) }
	}
	if prior == none && p.change.before <= node.start { return p.prefix(node) }
	if tree := p.trailing(node) { return tree }
	anchor := p.change.anchor(node, region) or { prior? }
	return anchor.replace(mut p)
}

fn (mut p Reparse) trailing(node Element) ?&Tree {
	if node.end != p.previous.tree.source.len { return none }
	if !p.previous.clean() { return none }
	region, start := node.trailing(p.change.start, p.change.before)?
	trivia := p.source.substr_unsafe(start, p.source.len)
	end := Lexed.leading(trivia, Kind.is_trivia, p.control) or { return none }
	if end != trivia.len { return none }
	return region.replace(p.source, p.fragment(trivia)?) or { none }
}

fn (mut p Reparse) align_prefix() ?&Parse {
	source := p.source
	change := p.change
	mut children := p.previous.tree.root().children()
	first := children.node()?
	if first.start < change.start || first.start >= change.before {
		return none
	}
	start := Lexed.leading(source, Kind.is_trivia, p.control) or { return none }
	if start == source.len {
		return none
	}
	prefix := source.substr_unsafe(0, start)
	original := p.previous.tree.source
	previous := original.substr_unsafe(0, first.start)
	if prefix == previous {
		return none
	}
	tail := original.substr_unsafe(first.start, original.len)
	intermediate := prefix + tail
	return p.buffer.revise(p.previous, intermediate, p.control) or { none }
}

fn (mut p Reparse) fragment(source string) ?Element {
	entry := p.previous.entry
	parsed := p.buffer.source(source, entry, p.control) or { return none }
	if !parsed.clean() { return none }
	return parsed.tree.root()
}

fn (mut p Reparse) prefix(first Element) ?&Tree {
	source := p.source
	end := first.start + p.change.after - p.change.before
	start := Lexed.leading(source, Kind.is_trivia, p.control) or { return none }
	if start != end {
		return none
	}
	fragment := p.fragment(source.substr_unsafe(0, end))?
	prefix := first.tree.root().prefix(first.kind)
	return prefix.replace(source, fragment) or { return none }
}

type Change = text.Change

fn (c Change) relocate[T](diagnostics []T) []T {
	mut relocated := []T{cap: diagnostics.len}
	shift := c.after - c.before
	for diagnostic in diagnostics {
		delta := if diagnostic.start >= c.before { shift } else { 0 }
		updated := T{
			...diagnostic
			start: diagnostic.start + delta
			end:   diagnostic.end + delta
		}
		relocated << updated
	}
	return relocated
}

fn (c Change) anchor(node Element, region Walk) ?EditAnchor {
	if node.start > c.start { return none }
	mut declaration := node
	mut walk := node.children()
	for declaration.kind != .function_declaration {
		declaration = walk.enclosing(c.start, c.before)?
	}
	body := declaration.lookup(.block)?
	end := body.end - 1
	if c.start <= body.start || c.start >= end { return none }
	if c.before < end { return EditAnchor{Walk.single(declaration), .function} }
	if node.kind != .function_declaration { return none }
	return EditAnchor{region, .body_tail}
}

enum EditBoundary {
	function
	body_tail
	stable_tail
}

struct EditAnchor {
	region   Walk
	boundary EditBoundary
}

fn (a EditAnchor) replace(mut reparse Reparse) ?&Tree {
	source := reparse.source
	mut original := a.region
	first := original.node()?
	single := a.boundary == .function
	previous := reparse.previous
	if single && previous.overlaps(first.start, first.end) { return none }
	if !single && !previous.clean() { return none }
	new_end := first.end + reparse.change.after - reparse.change.before
	end := if single { new_end } else { source.len }
	fragment := reparse.fragment(source.substr_unsafe(first.start, end))?
	mut children := fragment.children()
	head := children.node()?
	if single && children.node() != none { return none }
	if head.kind != first.kind { return none }
	if a.boundary == .stable_tail && !first.same_syntax(head) { return none }
	replacement := if single { head } else { fragment }
	return a.region.replace(source, replacement) or { return none }
}
