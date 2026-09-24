module parser

import modules.lexer { Lexed }
import modules.syntax { Event, Tree }

pub enum EntryPoint as u8 {
	expression
	type_expression
}

pub enum DiagnosticCode as u8 {
	expected_type
	expected_expression
	expected_token
	unexpected_token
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
	events      []Event
	tasks       []Task
	last        int
	diagnostics []Diagnostic
}

pub fn Parse.expression(input &Lexed) !&Parse {
	return EntryPoint.expression.parse(input)
}

pub fn Parse.type_expression(input &Lexed) !&Parse {
	return EntryPoint.type_expression.parse(input)
}

pub fn (entry EntryPoint) parse(input &Lexed) !&Parse {
	mut p := Parser{ input: input }
	root := p.start()
	p.trivia()
	step := match entry {
		.expression { Step.expression }
		.type_expression { Step.type_expression }
	}
	p.tasks << Task{ step: step }
	for p.tasks.len > 0 {
		task := p.tasks.pop()
		p.run(task)
	}
	if p.current() != .eof {
		p.report(.unexpected_token, .eof)
		marker := p.start()
		for p.current() != .eof {
			p.bump()
		}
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

fn (mut p Parser) complete(marker int, kind syntax.Kind) {
	event := p.events[marker]
	p.events[marker] = Event{ ...event, action: .start, kind: kind }
	p.events << Event{ action: .finish }
	p.last = marker
}

fn (mut p Parser) precede() int {
	left := p.last
	marker := p.start()
	event := p.events[left]
	p.events[left] = Event{ ...event, parent: marker - left }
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
	for p.cursor < p.input.kinds.len {
		token := p.input.token(p.cursor)
		if !token.kind.is_trivia() {
			break
		}
		width := token.end - token.start
		p.events << Event{ action: .token, token: token.kind, width: width }
		p.cursor++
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
