module parser

import modules.task { Control }
import modules.lexer { Lexed, TokenBuffer }
import modules.syntax { Builder, Element, Marker, Tree, TreeOutput }
import modules.text

struct Node {
	marker Marker @[required]
	kind   syntax.Kind
}

pub enum EntryPoint as u8 {
	file
	declarations
	expression
	type_expression
}

pub fn (entry EntryPoint) parse(input &Lexed) !&Parse {
	input.control.poll(0)!
	mut p := Parser{ entry: entry }
	return p.parse[&Parse](input)
}

pub fn (entry EntryPoint) source(source string, control Control) !&Parse {
	mut buffer := ParseBuffer{}
	return buffer.source(source, entry, control)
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

pub fn (issue Diagnostic) message() string {
	return match issue.code {
		.expected_token { 'expected ${issue.expected.description()}' }
		.invalid_format { 'invalid interpolation format' }
		else { issue.code.str().replace('_', ' ') }
	}
}

pub struct Diagnostics {
pub:
	lexical     []lexer.Diagnostic
	diagnostics []Diagnostic
}

pub fn (d &Diagnostics) clean() bool {
	return d.lexical.len == 0 && d.diagnostics.len == 0
}

pub fn (d &Diagnostics) overlaps(start int, end int) bool {
	return d.lexical.any(it.start <= end && it.end >= start)
		|| d.diagnostics.any(it.start <= end && it.end >= start)
}

@[heap; noinit]
pub struct Parse {
	Diagnostics
pub:
	entry EntryPoint
	tree  &Tree
}

pub fn (p &Parse) declaration_in(decl Element) ?Element {
	if !p.clean() { return none }
	tree := p.tree.in_source(decl.tree.source, decl.start) or { return none }
	child := tree.root().children().only_node()?
	if child.start != decl.start || child.end != decl.end { return none }
	return if child.kind == decl.kind { child } else { none }
}

pub struct ParseBuffer {
pub mut:
	limit uint = max_u32
mut:
	tokens TokenBuffer
	parser Parser
}

pub fn (mut b ParseBuffer) budget(bytes uint) {
	b.limit = bytes
	if bytes < max_u32 && b.capacity() > bytes { b.clear() }
}

pub fn (mut b ParseBuffer) clear() {
	b = ParseBuffer{ limit: b.limit }
}

pub fn (b &ParseBuffer) capacity() uint {
	return b.tokens.capacity() + b.parser.capacity()
}

pub fn (mut b ParseBuffer) source(source string, entry EntryPoint,
	control Control) !&Parse {
	return b.read[&Parse](source, entry, control)
}

pub fn (mut b ParseBuffer) read[T](source string, entry EntryPoint,
	control Control) !T {
	b.parser.entry = entry
	defer {
		b.parser.TokenCursor = TokenCursor{ input: lexer.empty_input }
		b.budget(b.limit)
	}
	return b.tokens.with_tokens[T, Parser](source, control, mut b.parser)
}

pub fn (mut b ParseBuffer) revise(previous &Parse, source string,
	control Control) !&Parse {
	control.poll(0)!
	original := previous.tree.source
	change := Change(text.Change.between(original, source))
	if change.start == original.len && change.start == source.len {
		return previous
	}
	if previous.entry !in [.file, .declarations] {
		return b.source(source, previous.entry, control)
	}
	mut p := Reparse{previous, source, change, control, &b}
	if aligned := p.align_prefix() {
		return b.revise(aligned, source, control)
	}
	tree := p.reparse() or {
		return b.source(source, previous.entry, control)
	}
	control.poll(0)!
	lexical := change.relocate(previous.lexical)
	diagnostics := change.relocate(previous.diagnostics)
	issues := Diagnostics{lexical, diagnostics}
	return &Parse{issues, previous.entry, tree}
}

struct Parser {
	TokenCursor = TokenCursor{ input: lexer.empty_input }
mut:
	entry       EntryPoint
	builder     Builder
	result      ?syntax.Completed
	pending     []Dispatch
	diagnostics []Diagnostic
	line_break  bool
}

fn (w &Parser) capacity() uint {
	tasks := uint(w.pending.cap) * sizeof(Dispatch)
	issues := uint(w.diagnostics.cap) * sizeof(Diagnostic)
	return w.builder.capacity() + tasks + issues
}

fn (mut p Parser) reset(input &Lexed, output TreeOutput) {
	p.TokenCursor = TokenCursor{ input: input }
	p.result = none
	p.line_break = false
	p.builder.reset(output)
	capacity := if p.entry == .declarations { 0 } else { input.kinds.len * 2 }
	p.builder.reserve(capacity)
	p.pending.clear()
	p.diagnostics.clear()
}

fn (mut p Parser) parse[T](input &Lexed) !T {
	$if T is Diagnostics {
		return p.recognize(input, .discard)
	} $else {
		issues := p.recognize(input, .record)!
		tree := p.builder.build(input.source)!
		return &Parse{issues, p.entry, tree}
	}
}

fn (mut p Parser) recognize(input &Lexed, output TreeOutput) !Diagnostics {
	input.control.poll(0)!
	p.reset(input, output)
	root := p.builder.start()
	p.trivia()
	first := match p.entry {
		.file, .declarations { Dispatch(Sequence{ marker: root, kind: .root }) }
		.expression { Expression{} }
		.type_expression { TypeMode.normal }
	}
	p.drive(first)
	input.control.poll(0)!
	if p.current() != .eof {
		p.report(.unexpected_token, .eof)
		remainder := p.builder.start()
		for p.current() != .eof {
			p.bump()
		}
		p.builder.complete(remainder, .error)
	}
	input.control.poll(0)!
	p.bump()
	p.builder.complete(root, .root)
	issues := p.diagnostics[..p.diagnostics.len].clone()
	return Diagnostics{input.diagnostics, issues}
}

fn (p &Parser) completed() syntax.Completed {
	return p.result or { panic('missing grammar result') }
}

fn (mut p Parser) open() Marker {
	marker := p.builder.start()
	p.bump()
	return marker
}

fn (mut p Parser) missing(code DiagnosticCode, expected lexer.Kind) {
	p.report(code, expected)
	p.builder.complete(p.builder.start(), .missing)
}

fn (mut p Parser) bump() {
	token := p.input.token(p.cursor)
	width := token.end - token.start
	p.builder.token(token.kind, width)
	p.cursor++
	p.trivia()
}

fn (mut p Parser) trivia() {
	p.line_break = false
	source := p.input.source
	for p.cursor < p.input.kinds.len {
		if !p.current().is_trivia() { return }
		token := p.input.token(p.cursor)
		gap := source.substr_unsafe(token.start, token.end)
		scan := token.kind == .whitespace && !p.line_break
		p.line_break = p.line_break || (scan && gap.contains_any('\r\n'))
		width := token.end - token.start
		p.builder.token(token.kind, width)
		p.cursor++
	}
}

fn (mut p Parser) report(code DiagnosticCode, expected lexer.Kind) {
	token := p.input.token(p.cursor)
	end := if code == .unexpected_token { token.end } else { token.start }
	p.diagnostics << Diagnostic{code, expected, token.start, end}
}

fn (mut p Parser) take(kind lexer.Kind) bool {
	if p.current() != kind { return false }
	p.bump()
	return true
}

fn (mut p Parser) expect_word() {
	if p.current().is_keyword() { p.bump() } else { p.expect(.identifier) }
}

fn (mut p Parser) expect(kind lexer.Kind) bool {
	if p.take(kind) { return true }
	p.missing(.expected_token, kind)
	return false
}
