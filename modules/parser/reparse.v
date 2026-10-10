module parser

import modules.lexer { Lexed }
import modules.syntax { Element, Tree, Walk }

struct Change {
	start  int
	before int
	after  int
}

pub fn (p &Parse) revise(source string) !&Parse {
	change := Change.between(p.tree.source, source)
	if change.start == p.tree.source.len && change.start == source.len {
		return p
	}
	if p.entry != .file { return p.entry.parse(Lexed.new(source)) }
	if aligned := p.align_prefix(source, change) {
		return aligned.revise(source)
	}
	tree := p.reparse(source, change) or {
		return Parse.file(Lexed.new(source))
	}
	lexical := change.relocate(p.lexical)
	diagnostics := change.relocate(p.diagnostics)
	return &Parse{p.entry, tree, lexical, diagnostics}
}

fn (p &Parse) reparse(source string, change Change) ?&Tree {
	root := p.tree.root()
	mut children := root.children()
	first := children.node() or { return none }
	if change.before <= first.start {
		return change.reparse_prefix(source, first)
	}
	function := change.function(p.tree) or {
		return p.reparse_tail(source, change)
	}
	start, end := function.start, function.end
	lexical_overlap := p.lexical.any(it.start <= end && it.end >= start)
	if lexical_overlap {
		return none
	}
	diagnostic_overlap := p.diagnostics.any(it.start <= end && it.end >= start)
	if diagnostic_overlap {
		return none
	}
	revised_end := end + change.after - change.before
	fragment := Parse.fragment(source[start..revised_end])?
	mut nodes := fragment.children()
	replacement := nodes.node()?
	if replacement.kind != .function_declaration { return none }
	if nodes.node() != none { return none }
	region := Walk.single(function)
	return region.replace(source, replacement) or { return none }
}

fn (p &Parse) align_prefix(source string, change Change) ?&Parse {
	mut children := p.tree.root().children()
	first := children.node()?
	if change.start > first.start { return none }
	if change.before <= first.start { return none }
	start := Lexed.leading(source)
	if start == source.len { return none }
	prefix := source[..start]
	if prefix == p.tree.source[..first.start] { return none }
	intermediate := prefix + p.tree.source[first.start..]
	return p.revise(intermediate) or { return none }
}

fn (p &Parse) reparse_tail(source string, change Change) ?&Tree {
	if p.lexical.len + p.diagnostics.len != 0 { return none }
	region := change.tail(p.tree)?
	mut original := region
	first := original.node()?
	fragment := Parse.fragment(source[first.start..])?
	mut children := fragment.children()
	if !first.same_syntax(children.node()?) { return none }
	return region.replace(source, fragment) or { return none }
}

fn Parse.fragment(source string) ?Element {
	parsed := Parse.file(Lexed.new(source)) or { return none }
	if parsed.lexical.len + parsed.diagnostics.len != 0 {
		return none
	}
	return parsed.tree.root()
}

fn Change.between(before string, after string) Change {
	mut start := 0
	limit := int_min(before.len, after.len)
	for start < limit {
		if before[start] != after[start] { break }
		start++
	}
	mut left, mut right := before.len, after.len
	for left > start && right > start {
		if before[left - 1] != after[right - 1] { break }
		left--
		right--
	}
	return Change{start, left, right}
}

fn (c Change) function(tree &Tree) ?Element {
	mut walk := tree.root().children()
	for {
		node := walk.next() or { return none }
		contains_start := node.start <= c.start
		contains_end := node.end >= c.before
		if !contains_start || !contains_end { continue }
		if node.kind == .token { return none }
		if node.kind != .function_declaration {
			walk = node.children()
			continue
		}
		body := node.lookup(.block)?
		inside := c.start > body.start && c.before < body.end - 1
		if !inside { return none }
		return node
	}
}

fn (c Change) tail(tree &Tree) ?Walk {
	mut children := tree.root().children()
	mut region := ?Walk(none)
	for {
		before := children
		node := children.next() or { break }
		if node.end >= c.start { break }
		if node.kind == .token { continue }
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

fn (c Change) reparse_prefix(source string, first Element) ?&Tree {
	end := first.start + c.after - c.before
	if Lexed.leading(source) != end { return none }
	fragment := Parse.fragment(source[..end])?
	mut nodes := fragment.children()
	if nodes.node() != none { return none }
	prefix := first.tree.root().prefix(first.kind)
	return prefix.replace(source, fragment) or { return none }
}
