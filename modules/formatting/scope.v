module formatting

import modules.lexer { Kind, Scanner, Token }
import modules.task { Control }

enum FormatDirective {
	off
	on
}

fn FormatDirective.read(comment string) ?FormatDirective {
	if comment.starts_with('// vfmt off') { return .off }
	if comment.starts_with('// vfmt on') { return .on }
	return none
}

struct Delimiter {
	close Kind
	start int
}

pub struct IndentCursor {
mut:
	scan    Scanner = Scanner{ source: '' }
	opens   []Delimiter
	anchor  ?int
	newline bool
	format  FormatDirective = .on
}

fn (mut ctx IndentCursor) observe(token Token) {
	prefix := ctx.scan.source
	kind := token.kind
	if kind == .whitespace {
		gap := prefix.substr_unsafe(token.start, token.end)
		ctx.newline = ctx.newline || gap.contains_any('\r\n')
		return
	}
	if kind == .line_comment {
		comment := prefix.substr_unsafe(token.start, token.end)
		ctx.format = FormatDirective.read(comment) or { ctx.format }
		return
	}
	if kind.is_trivia() { return }
	if ctx.newline && !kind.continues_expression() { ctx.anchor = none }
	anchor := ctx.anchor or { token.start }
	ctx.anchor = anchor
	ctx.newline = false
	if close := kind.closer() {
		ctx.opens << Delimiter{close, anchor}
		ctx.anchor = none
		return
	}
	match kind {
		.comma, .semicolon { ctx.anchor = none }
		.right_paren, .right_brace, .right_bracket { ctx.close(kind) }
		.interpolation_end, .string_end { ctx.close(kind) }
		else {}
	}
}

fn (mut ctx IndentCursor) close(kind Kind) {
	if ctx.opens.len == 0 { return }
	open := ctx.opens.pop()
	if open.close == kind {
		ctx.anchor = open.start
		return
	}
	ctx.opens.clear()
	ctx.anchor = none
}

fn (mut ctx IndentCursor) advance(prefix string, control Control) bool {
	if !prefix.starts_with(ctx.scan.source) { ctx = IndentCursor{} }
	ctx.scan = Scanner{ ...ctx.scan, source: prefix }
	for step := 0; ; step++ {
		if control.checkpoint(step) { break }
		token := ctx.scan.next() or { return ctx.format == .on }
		if token.end == prefix.len && token.kind != .whitespace { break }
		ctx.observe(token)
	}
	ctx = IndentCursor{}
	return false
}
