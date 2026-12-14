module parser

import modules.task { Control }
import modules.text { Change }
import modules.lexer { Kind, Lexed, Scanner }
import modules.syntax { Element, Tree, Walk }

struct Reparse {
	Change
	source   string
	control  Control
	previous &Parse
mut:
	buffer &ParseBuffer
}

fn (mut p Reparse) reparse() ?&Tree {
	if p.previous.entry !in [.file, .declarations] { return none }
	mut walk := p.previous.tree.root().children()
	mut prior := ?EditAnchor(none)
	mut region := walk
	mut node := walk.next()?
	for {
		if node.kind != .token && node.end >= p.start { break }
		if node.kind != .token { prior = EditAnchor{region, .stable_tail} }
		region = walk
		node = walk.next() or { return prior?.replace(mut p) }
	}
	if prior == none && p.start <= node.start {
		return p.prefix(node)
	}
	if tree := p.trailing(node) { return tree }
	anchor := p.anchor(node, region) or { prior? }
	return anchor.replace(mut p)
}

fn (mut p Reparse) trailing(node Element) ?&Tree {
	if node.end != p.previous.tree.source.len { return none }
	if !p.previous.clean() { return none }
	region, start := node.trailing(p.start, p.before)?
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

fn (mut p Reparse) prefix(first Element) ?&Tree {
	if p.before > first.start { return none }
	if p.previous.overlaps(0, first.start) { return none }
	mut old := first.walk()
	head := old.token()?
	start := first.start + p.after - p.before
	mut scan := Scanner{ source: p.source }
	for step := 0; ; step++ {
		if p.control.checkpoint(step) { return none }
		token := scan.next()?
		if token.kind.is_trivia() { continue }
		if token.start != start || token.kind != head.token { return none }
		break
	}
	fragment := p.fragment(p.source.substr_unsafe(0, start))?
	region := first.tree.root().prefix(first.kind)
	return region.replace(p.source, fragment) or { none }
}

fn (c &Reparse) relocate[T](diagnostics []T) []T {
	shift := c.after - c.before
	if diagnostics.len == 0 || shift == 0 { return diagnostics }
	mut relocated := diagnostics.clone()
	for mut issue in relocated {
		if issue.start < c.start { continue }
		start, end := issue.start + shift, issue.end + shift
		issue = T{ ...issue, start: start, end: end }
	}
	return relocated
}

fn (c &Reparse) anchor(node Element, region Walk) ?EditAnchor {
	if node.start > c.start { return none }
	mut declaration := node
	mut walk := node.children()
	for declaration.kind != .function_declaration {
		declaration = walk.enclosing(c.start, c.before)?
	}
	body := declaration.lookup(.block)?
	end := body.end - 1
	if c.start <= body.start || c.start >= end { return none }
	if c.before < end {
		return EditAnchor{Walk.single(declaration), .function}
	}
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
	shift := reparse.after - reparse.before
	region, guard := a.region.through_next(reparse.before)
	mut end := if single { first.end + shift } else { source.len }
	if guard != none { end = guard.end + shift }
	fragment := reparse.fragment(source.substr_unsafe(first.start, end))?
	mut children := fragment.children()
	head := children.node()?
	if single && children.node() != none { return none }
	if head.kind != first.kind { return none }
	if a.boundary == .stable_tail && !first.same_syntax(head) { return none }
	if guard != none {
		offset := guard.start + shift - first.start
		last := children.at_offset(offset, guard.kind)?
		if !guard.same_syntax(last) { return none }
	}
	replacement := if single { head } else { fragment }
	return region.replace(source, replacement) or { none }
}
