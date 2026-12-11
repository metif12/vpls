module syntax

import modules.lexer { Lexed }
import modules.parser { EntryPoint, Parse }
import modules.syntax { Element }
import strconv

pub struct SyntaxModel {
pub:
	input &Lexed
	entry EntryPoint = .expression
}

pub enum SyntaxResult {
	accepted
	rejected
}

pub fn (result SyntaxResult) parse(source string, entry EntryPoint) !&Parse {
	parsed := entry.source(source)!
	assert (parsed.diagnostics.len == 0) == (result == .accepted), source
	root := parsed.tree.root()
	assert root.end == source.len, source
	assert root.text() == source, source
	return parsed
}

pub fn (result SyntaxResult) check(sources []string, entry EntryPoint) ! {
	for source in sources { result.parse(source, entry)! }
}

pub fn SyntaxModel.valid(source string, entry EntryPoint) !&Parse {
	model := SyntaxModel{Lexed.new(source), entry}
	parsed := model.check()!
	assert parsed.diagnostics.len == 0, source
	return parsed
}

pub fn SyntaxModel.recover_statement(statement string) ! {
	next := 'fn next() {}'
	source := 'fn broken() { ' + statement + '\n' + next
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len > 0, statement
	mut items := parsed.tree.root().children()
	first := items.next() or { return error(statement) }
	second := items.next() or { return error(statement) }
	assert first.kind == .function_declaration
	assert second.text() == next, statement
	assert parsed.tree.root().text() == source
}

pub fn (m SyntaxModel) check() !&Parse {
	parsed := m.entry.parse(m.input) or {
		return error('${m.entry}: ${err}; source=${m.input.source}')
	}
	m.verify(parsed)
	m.deterministic(parsed)!
	return parsed
}

pub fn (m SyntaxModel) verify(parsed &Parse) {
	assert parsed.tree.source == m.input.source
	root := parsed.tree.root()
	assert root.kind == .root
	assert root.start == 0
	assert root.end == m.input.source.len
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
		verify_node_extent(element)
	}
	assert token_index == m.input.kinds.len
	for diagnostic in parsed.diagnostics {
		assert diagnostic.start >= 0
		assert diagnostic.start <= diagnostic.end
		assert diagnostic.end <= m.input.source.len
	}
}

fn verify_node_extent(element Element) {
	mut offset := element.start
	for child in element.children() {
		assert child.start == offset
		assert child.end <= element.end
		offset = child.end
	}
	assert offset == element.end
	if element.kind == .missing {
		assert element.start == element.end
	}
}

pub fn (m SyntaxModel) deterministic(parsed &Parse) ! {
	repeated := m.entry.parse(m.input)!
	assert parsed.Diagnostics == repeated.Diagnostics
	assert parsed.tree.root().same_syntax(repeated.tree.root())
}

pub fn SyntaxModel.evaluate(element Element) !i64 {
	literal := element.kind == .literal
	mut values := []i64{}
	mut operator := lexer.Kind.eof
	mut children := element.children()
	for child in children {
		numeric := child.kind == .token && child.token == .number
		if literal && numeric {
			return strconv.parse_int(child.text(), 10, 64)
		}
		if literal {
			continue
		}
		if child.kind != .token {
			values << SyntaxModel.evaluate(child)!
		} else if child.token in [.plus, .minus, .star] {
			operator = child.token
		}
	}
	if literal {
		return error('missing numeric literal')
	}
	if values.len == 1 {
		return values[0]
	}
	if values.len != 2 {
		detail := '${element.kind}, ${values.len} operands'
		return error('not an arithmetic expression: ${detail}')
	}
	return match operator {
		.plus { values[0] + values[1] }
		.minus { values[0] - values[1] }
		.star { values[0] * values[1] }
		else { return error('unsupported arithmetic operator') }
	}
}
