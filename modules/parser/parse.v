module parser

import modules.lexer { Lexed }
import modules.syntax { Event, Tree }

struct Parsed {
	index   int
	present bool
}

struct Node {
	marker int
	kind   syntax.Kind
}

pub enum EntryPoint as u8 {
	file
	expression
	type_expression
}

pub enum DiagnosticCode as u8 {
	expected_declaration
	expected_type
	expected_expression
	expected_token
	unexpected_token
	invalid_format
}

pub struct Diagnostic {
pub:
	code     DiagnosticCode
	expected lexer.Kind
	start    int
	end      int
}

@[heap; noinit]
pub struct Parse {
pub:
	tree        &Tree
	lexical     []lexer.Diagnostic
	diagnostics []Diagnostic
}

struct Parser {
	input &Lexed
mut:
	cursor      int
	next        int
	line_break  bool
	events      []Event
	machine     Machine
	diagnostics []Diagnostic
}

pub fn Parse.file(input &Lexed) !&Parse {
	return EntryPoint.file.parse(input)
}

pub fn Parse.expression(input &Lexed) !&Parse {
	return EntryPoint.expression.parse(input)
}

pub fn Parse.type_expression(input &Lexed) !&Parse {
	return EntryPoint.type_expression.parse(input)
}

pub fn (entry EntryPoint) parse(input &Lexed) !&Parse {
	mut p := Parser{
		input:  input
		events: []Event{cap: input.kinds.len * 3}
	}
	root := p.start()
	p.trivia()
	match entry {
		.file { p.machine.push(0, Parser.file_items) }
		.expression { p.machine.push(Expression{}, Parser.expression) }
		.type_expression { p.machine.push(TypeMode.normal, Parser.parse_type) }
	}
	p.drive()
	mut remainder := ?int(none)
	if p.current() != .eof {
		p.report(.unexpected_token, .eof)
		remainder = p.start()
	}
	for p.current() != .eof {
		p.bump()
	}
	if marker := remainder {
		p.complete(marker, .error)
	}
	p.bump()
	p.complete(root, .root)
	tree := Tree.build(input.source, p.events)!
	return &Parse{tree, input.diagnostics, p.diagnostics}
}

fn (p &Parser) current() lexer.Kind {
	return p.input.kinds[p.cursor]
}

fn (mut p Parser) start() int {
	index := p.events.len
	p.events << Event{ action: .pending }
	return index
}

fn (mut p Parser) complete(marker int, kind syntax.Kind) Parsed {
	assert p.events[marker].action == .pending
	mut event := &p.events[marker]
	event.action = .start
	event.kind = kind
	p.events << Event{ action: .finish }
	return Parsed{marker, true}
}

fn (mut p Parser) precede(left Parsed) int {
	assert left.present
	assert p.events[left.index].parent == 0
	marker := p.start()
	p.events[left.index].parent = marker - left.index
	return marker
}

fn (mut p Parser) bump() {
	token := p.input.token(p.cursor)
	width := token.end - token.start
	p.events << Event{ action: .token, token: token.kind, width: width }
	p.cursor++
	p.trivia()
}

fn (mut p Parser) trivia() {
	p.line_break = false
	if p.cursor >= p.input.kinds.len {
		return
	}
	source := p.input.source
	mut token := p.input.token(p.cursor)
	for token.kind.is_trivia() {
		gap := unsafe { source.substr_unsafe(token.start, token.end) }
		scan := token.kind == .whitespace && !p.line_break
		p.line_break = p.line_break || (scan && gap.contains_any('\r\n'))
		width := token.end - token.start
		p.events << Event{ action: .token, token: token.kind, width: width }
		p.cursor++
		token = p.input.token(p.cursor)
	}
}

fn (mut p Parser) report(code DiagnosticCode, expected lexer.Kind) {
	token := p.input.token(p.cursor)
	end := if code == .unexpected_token { token.end } else { token.start }
	p.diagnostics << Diagnostic{code, expected, token.start, end}
}

fn (mut p Parser) expect(kind lexer.Kind) {
	if p.current() == kind {
		p.bump()
		return
	}
	p.report(.expected_token, kind)
	marker := p.start()
	p.complete(marker, .missing)
}

fn (mut p Parser) peek() lexer.Kind {
	if p.next > p.cursor {
		return p.input.kinds[p.next]
	}
	p.next = int_min(p.cursor + 1, p.input.kinds.len - 1)
	mut kind := p.input.kinds[p.next]
	for kind.is_trivia() {
		p.next++
		kind = p.input.kinds[p.next]
	}
	return kind
}

fn (mut p Parser) declaration_start() bool {
	return match p.current() {
		.attribute_start { true }
		.kw_module, .kw_import, .kw_const, .kw_type, .kw_pub { true }
		.kw_enum, .kw_interface, .kw_global { true }
		.kw_struct, .kw_union { p.peek() != .left_brace }
		.kw_fn { p.peek() == .identifier }
		else { false }
	}
}

fn (p &Parser) token_word(index int, word string) bool {
	token := p.input.token(index)
	if token.kind != .identifier || token.end - token.start != word.len {
		return false
	}
	for offset, byte in word {
		if p.input.source[token.start + offset] != byte {
			return false
		}
	}
	return true
}

fn (p &Parser) next_on_line(index int) ?lexer.Kind {
	mut next := index + 1
	if next >= p.input.kinds.len {
		return none
	}
	mut kind := p.input.kinds[next]
	for kind.is_trivia() {
		next++
		kind = p.input.kinds[next]
	}
	mut offset := p.input.token(index).end
	end := p.input.token(next).start
	mut same_line := true
	for offset < end && same_line {
		same_line = p.input.source[offset] !in [`\n`, `\r`]
		offset++
	}
	return if same_line { kind } else { none }
}
