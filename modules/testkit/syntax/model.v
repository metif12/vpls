module syntax

import modules.lexer { Lexed, Token }
import modules.parser { EntryPoint, Parse }
import modules.syntax { Element }
import strconv

pub struct SyntaxModel {
pub:
	input &Lexed
	entry EntryPoint = .expression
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

	mut index := 0
	for element in parsed.tree.walk() {
		assert element.start >= 0
		assert element.start <= element.end
		assert element.end <= m.input.source.len
		index = m.verify_element(element, index)
	}
	assert index == m.input.kinds.len
	for diagnostic in parsed.diagnostics {
		assert diagnostic.start >= 0
		assert diagnostic.start <= diagnostic.end
		assert diagnostic.end <= m.input.source.len
	}
}

fn (m SyntaxModel) verify_element(element Element, index int) int {
	if element.kind == .token {
		actual := Token{element.token, element.start, element.end}
		assert actual == m.input.token(index)
		return index + 1
	}
	mut offset := element.start
	for child in element.children() {
		assert child.start == offset
		assert child.end <= element.end
		offset = child.end
	}
	assert offset == element.end
	if element.kind == .missing {
		assert offset == element.start
	}
	return index
}

pub fn (m SyntaxModel) deterministic(parsed &Parse) ! {
	repeated := m.entry.parse(m.input)!
	assert parsed.Diagnostics == repeated.Diagnostics
	assert parsed.tree.root().same_syntax(repeated.tree.root())
}

pub fn SyntaxModel.evaluate(element Element) !i64 {
	mut children := element.children()
	if element.kind == .literal {
		token := children.token() or { return error('missing literal') }
		if token.token != .number { return error('expected a number') }
		return strconv.parse_int(token.borrowed_text(), 10, 64)
	}

	mut operator := lexer.Kind.eof
	mut values := [2]i64{}
	mut count := 0
	for child in children {
		if child.token in [.plus, .minus, .star] { operator = child.token }
		if child.kind == .token { continue }
		if count == values.len { return error('too many operands') }
		values[count] = SyntaxModel.evaluate(child)!
		count++
	}
	if count == 0 { return error('missing operand') }
	if count == 1 { return values[0] }
	return match operator {
		.plus { values[0] + values[1] }
		.minus { values[0] - values[1] }
		.star { values[0] * values[1] }
		else { return error('unsupported arithmetic operator') }
	}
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
