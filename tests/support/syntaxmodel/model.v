module syntaxmodel

import modules.lexer { Lexed }
import modules.parser { EntryPoint, Parse }
import modules.syntax { Element }
import strconv

pub struct SyntaxModel {
pub:
	input &Lexed
	entry EntryPoint = .expression
}

pub fn (m SyntaxModel) verify(parsed &Parse) {
	assert parsed.tree.source == m.input.source
	assert parsed.tree.root().start == 0
	assert parsed.tree.root().end == m.input.source.len
	assert parsed.lexical == m.input.diagnostics
	mut token_index := 0
	mut walk := parsed.tree.walk()
	for element in walk {
		assert element.start >= 0
		assert element.end <= m.input.source.len
		assert element.start <= element.end
		if element.kind == .token {
			token := m.input.token(token_index)
			assert element.token == token.kind
			assert element.start == token.start
			assert element.end == token.end
			token_index++
			continue
		}
		mut offset := element.start
		mut children := element.children()
		for child in children {
			assert child.start == offset
			assert child.end <= element.end
			offset = child.end
		}
		assert offset == element.end
		if element.kind == .missing {
			assert element.start == element.end
		}
	}
	assert token_index == m.input.kinds.len
	for diagnostic in parsed.diagnostics {
		assert diagnostic.start >= 0
		assert diagnostic.start <= diagnostic.end
		assert diagnostic.end <= m.input.source.len
	}
}

pub fn (m SyntaxModel) deterministic(parsed &Parse) ! {
	repeated := m.entry.parse(m.input)!
	assert parsed.diagnostics == repeated.diagnostics
	mut left := parsed.tree.walk()
	mut right := repeated.tree.walk()
	for element in left {
		other := right.next() or { panic('missing tree element') }
		assert element.kind == other.kind
		assert element.token == other.token
		assert element.start == other.start
		assert element.end == other.end
	}
	assert right.next() == none
}

pub fn SyntaxModel.evaluate(element Element) !i64 {
	if element.kind == .literal {
		mut tokens := element.children()
		for token in tokens {
			if token.kind == .token && token.token == .number {
				return strconv.parse_int(token.text(), 10, 64)
			}
		}
		return error('missing numeric literal')
	}
	mut values := []i64{}
	mut operator := lexer.Kind.eof
	mut children := element.children()
	for child in children {
		if child.kind != .token {
			values << SyntaxModel.evaluate(child)!
		} else if child.token in [.plus, .minus, .star] {
			operator = child.token
		}
	}
	if values.len == 1 {
		return values[0]
	}
	if values.len != 2 {
		return error('not an arithmetic expression')
	}
	return match operator {
		.plus { values[0] + values[1] }
		.minus { values[0] - values[1] }
		.star { values[0] * values[1] }
		else { return error('unsupported arithmetic operator') }
	}
}
