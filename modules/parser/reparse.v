module parser

import modules.task { Control }
import modules.text
import modules.lexer { Lexed }
import modules.syntax { Element, Tree, Walk }

struct Reparse {
	previous &Parse
	control  Control
mut:
	buffer &ParseBuffer
}

fn (mut p Reparse) reparse(source string, change Change) ?&Tree {
	if trivia := p.reparse_trivia(source, change) {
		return trivia
	}
	root := p.previous.tree.root()
	mut children := root.children()
	first := children.node() or { return none }
	if change.before <= first.start {
		return p.reparse_prefix(source, change, first)
	}
	function := change.function(p.previous.tree) or {
		return p.reparse_tail(source, change)
	}
	start, end := function.start, function.end
	if p.previous.overlaps(start, end) { return none }
	revised_end := end + change.after - change.before
	content := source.substr_unsafe(start, revised_end)
	fragment := p.fragment(content)?
	replacement := fragment.children().only_node()?
	if replacement.kind != .function_declaration {
		return none
	}
	region := Walk.single(function)
	return region.replace(source, replacement) or { return none }
}

fn (mut p Reparse) reparse_trivia(source string, change Change) ?&Tree {
	if p.previous.lexical.len + p.previous.diagnostics.len != 0 {
		return none
	}
	length := p.previous.tree.source.len
	mut children := p.previous.tree.root().children()
	point := int_min(change.start, length - 1)
	node := children.enclosing(point, change.before)?
	if node.kind == .token || node.end != length { return none }
	region, start := node.trailing(change.start, change.before)?
	fragment := source.substr_unsafe(start, source.len)
	if Lexed.leading(fragment) != fragment.len { return none }
	replacement := p.fragment(fragment)?
	return region.replace(source, replacement) or { return none }
}

fn (mut p Reparse) align_prefix(source string, change Change) ?&Parse {
	mut children := p.previous.tree.root().children()
	first := children.node()?
	if first.start < change.start || first.start >= change.before {
		return none
	}
	start := Lexed.leading(source)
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

fn (mut p Reparse) reparse_tail(source string, change Change) ?&Tree {
	if p.previous.lexical.len + p.previous.diagnostics.len != 0 {
		return none
	}
	region := change.tail(p.previous.tree)?
	mut original := region
	first := original.node()?
	content := source.substr_unsafe(first.start, source.len)
	fragment := p.fragment(content)?
	mut children := fragment.children()
	if !first.same_syntax(children.node()?) {
		return none
	}
	return region.replace(source, fragment) or { return none }
}

fn (mut p Reparse) fragment(source string) ?Element {
	entry := p.previous.entry
	parsed := p.buffer.source(source, entry, p.control) or { return none }
	if parsed.lexical.len + parsed.diagnostics.len != 0 {
		return none
	}
	return parsed.tree.root()
}

fn (mut p Reparse) reparse_prefix(source string, c Change, first Element) ?&Tree {
	end := first.start + c.after - c.before
	if Lexed.leading(source) != end {
		return none
	}
	fragment := p.fragment(source.substr_unsafe(0, end))?
	prefix := first.tree.root().prefix(first.kind)
	return prefix.replace(source, fragment) or { return none }
}

type Change = text.Change

fn (c Change) function(tree &Tree) ?Element {
	mut walk := tree.root().children()
	for {
		node := walk.enclosing(c.start, c.before)?
		if node.kind != .function_declaration { continue }
		body := node.lookup(.block)?
		inside := c.start > body.start && c.before < body.end - 1
		if !inside {
			return none
		}
		return node
	}
}

fn (c Change) tail(tree &Tree) ?Walk {
	mut children := tree.root().children()
	mut region := ?Walk(none)
	for {
		before := children
		node := children.next() or { break }
		if node.end >= c.start {
			break
		}
		if node.kind == .token {
			continue
		}
		region = before
	}
	return region
}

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
