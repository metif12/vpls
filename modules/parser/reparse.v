module parser

import modules.task { Control }
import modules.text
import modules.lexer { Kind, Lexed }
import modules.syntax { Element, Tree, Walk }

struct Reparse {
	source  string
	control Control
mut:
	buffer   &ParseBuffer
	previous &Parse
}

fn (mut p Reparse) advance() ? {
	if p.previous.entry !in [.file, .declarations] { return none }
	original := p.previous.tree.source
	change := Change(text.Change.between(original, p.source))
	tree := p.reparse(change)?
	shift := tree.source.len - original.len
	lexical := change.relocate(p.previous.lexical, shift)
	diagnostics := change.relocate(p.previous.diagnostics, shift)
	issues := Diagnostics{lexical, diagnostics}
	p.previous = &Parse{issues, p.previous.entry, tree}
}

fn (mut p Reparse) reparse(change Change) ?&Tree {
	mut walk := p.previous.tree.root().children()
	mut prior := ?EditAnchor(none)
	mut region := walk
	mut node := walk.next()?
	for node.kind == .token || node.end < change.start {
		if node.kind != .token { prior = EditAnchor{region, .stable_tail} }
		region = walk
		node = walk.next() or { return prior?.replace(mut p) }
	}
	if prior == none && change.start <= node.start {
		return p.prefix(node, change)
	}
	if tree := p.trailing(node, change) { return tree }
	anchor := change.anchor(node, region) or { prior? }
	return anchor.replace(mut p)
}

fn (mut p Reparse) trailing(node Element, change Change) ?&Tree {
	if node.end != p.previous.tree.source.len { return none }
	if !p.previous.clean() { return none }
	region, start := node.trailing(change.start, change.before)?
	trivia := p.source.substr_unsafe(start, p.source.len)
	end := Lexed.leading(trivia, Kind.is_trivia, p.control) or { return none }
	if end != trivia.len { return none }
	return region.replace(p.source, p.fragment(trivia)?) or { none }
}

fn (mut p Reparse) fragment(source string) ?Element {
	entry := p.previous.entry
	parsed := p.buffer.source(source, entry, p.control) or { return none }
	if !parsed.clean() { return none }
	return parsed.tree.root()
}

fn (mut p Reparse) prefix(first Element, change Change) ?&Tree {
	source := p.source
	start := Lexed.leading(source, Kind.is_trivia, p.control) or { return none }
	prefix := source.substr_unsafe(0, start)
	original := p.previous.tree.source
	if original.substr_unsafe(0, first.start) == prefix { return none }
	mut aligned := source
	if change.before > first.start {
		if start == source.len { return none }
		tail := original.substr_unsafe(first.start, original.len)
		aligned = prefix + tail
	}
	fragment := p.fragment(prefix)?
	region := first.tree.root().prefix(first.kind)
	return region.replace(aligned, fragment) or { none }
}

type Change = text.Change

fn (c Change) relocate[T](diagnostics []T, shift int) []T {
	if diagnostics.len == 0 || shift == 0 { return diagnostics }
	mut relocated := diagnostics.clone()
	for mut issue in relocated {
		if issue.start < c.start { continue }
		start, end := issue.start + shift, issue.end + shift
		issue = T{ ...issue, start: start, end: end }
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
	shift := source.len - previous.tree.source.len
	end := if single { first.end + shift } else { source.len }
	fragment := reparse.fragment(source.substr_unsafe(first.start, end))?
	mut children := fragment.children()
	head := children.node()?
	if single && children.node() != none { return none }
	if head.kind != first.kind { return none }
	if a.boundary == .stable_tail && !first.same_syntax(head) { return none }
	replacement := if single { head } else { fragment }
	return a.region.replace(source, replacement) or { return none }
}
