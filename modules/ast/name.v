module ast

import modules.syntax { Element }
import strings

@[noinit]
pub struct Name {
	width int
pub:
	syntax Element
	start  int
	end    int
}

pub fn Name.cast(node Element) ?Name {
	match node.kind {
		.declaration_name, .operator_name, .parameter_name {}
		else { return none }
	}
	mut tokens := node.children()
	mut start := node.end
	mut end := node.start
	mut width := 0
	for {
		token := tokens.token() or { break }
		start = int_min(start, token.start)
		end = token.end
		width += token.end - token.start
	}
	if start >= end {
		return none
	}
	return Name{width, node, start, end}
}

pub fn (n Name) text() string {
	source := n.syntax.tree.source
	if n.width == n.end - n.start {
		return source[n.start..n.end]
	}
	mut name := strings.new_builder(n.width)
	mut tokens := n.syntax.children()
	for {
		token := tokens.token() or { break }
		token.write_to(mut name)
	}
	return name.str()
}
