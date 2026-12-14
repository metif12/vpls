module formatting

import modules.hir { Span }
import modules.lexer { Kind, Scanner, Token }
import modules.task { Control }
import modules.text { Line, Replacement, Snapshot }

pub const newline_trigger = '\n'
const closers = {
	u8(`}`): Kind.right_brace
	u8(`]`): Kind.right_bracket
	u8(`)`): Kind.right_paren
}
pub const closing_triggers = closers.keys().map(it.ascii_str())

@[noinit]
pub struct TypedLine {
	source &Snapshot
	indent Span
	closer ?Kind
}

fn TypedLine.indent_of(content string, line Line) Span {
	mut end := line.start
	for end < line.end {
		if content[end] !in [` `, `\t`] { break }
		end++
	}
	return Span{line.start, end}
}

pub fn TypedLine.at(source &Snapshot, offset int, ch string,
	control Control) ?TypedLine {
	content := source.content
	mut row := source.line_containing(offset)?
	mut indent := TypedLine.indent_of(content, row)
	if ch == newline_trigger && offset > indent.end {
		if offset != row.end || row.end == row.next { return none }
		row = source.line_containing(row.next)?
		indent = TypedLine.indent_of(content, row)
	}
	if indent.start == 0 { return none }
	first := content[indent.end] or { u8(0) }
	closer := if kind := closers[first] { ?Kind(kind) } else { none }
	if ch == newline_trigger {
		body := content.substr_unsafe(indent.end, row.end)
		if TypedLine.protected(body, control) { return none }
	} else {
		if offset < indent.end || offset > indent.end + 1 { return none }
		if closer == none || ch.len != 1 || ch[0] != first { return none }
	}
	return TypedLine{source, indent, closer}
}

fn TypedLine.protected(body string, control Control) bool {
	if FormatDirective.read(body) != none { return true }
	if !body.contains_u8(`:`) { return false }
	mut last := Kind.eof
	mut tokens := Scanner{ source: body }
	for step := 0; ; step++ {
		if control.checkpoint(step) { return true }
		token := tokens.next() or { break }
		if !token.kind.is_trivia() { last = token.kind }
	}
	return last == .colon
}

const max_indent_growth = 64 * 1024

enum IndentLevel {
	aligned
	nested
}

pub struct IndentStyle {
pub:
	tab_size u32 @[required]
	spaces   bool
}

fn (s IndentStyle) columns(indent string) i64 {
	tab := i64(s.tab_size)
	mut columns := i64(0)
	for byte in indent {
		columns += if byte == `\t` { tab - columns % tab } else { 1 }
	}
	return columns
}

fn (s IndentStyle) indent(base string, current string,
	level IndentLevel) ?string {
	nested := level == .nested
	if s.tab_size == 0 {
		extra := nested && !s.spaces
		length := base.len + int(extra)
		if nested && current.len > length { return none }
		wanted := if extra { base + '\t' } else { base }
		return if current == wanted { none } else { wanted }
	}
	mut columns := s.columns(base)
	if nested { columns += s.tab_size }
	if nested && s.columns(current) > columns { return none }
	tabs := if s.spaces { i64(0) } else { columns / s.tab_size }
	spaces := columns - tabs * s.tab_size
	length := tabs + spaces
	if length > i64(base.len) + max_indent_growth { return none }
	if length == current.len {
		left := current.substr_unsafe(0, int(tabs))
		right := current.substr_unsafe(int(tabs), current.len)
		if !left.contains_u8(` `) && !right.contains_u8(`\t`) { return none }
	}
	return '\t'.repeat(int(tabs)) + ' '.repeat(int(spaces))
}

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

pub fn (mut ctx IndentCursor) edit(line TypedLine, style IndentStyle,
	control Control) ?Replacement {
	source := line.source
	prefix := source.content.substr_unsafe(0, line.indent.start)
	if !ctx.advance(prefix, control) { return none }
	open := ctx.opens[ctx.opens.len - 1] or { return none }
	if open.close in [.string_end, .interpolation_end] { return none }
	mut level := IndentLevel.nested
	if expected := line.closer {
		if open.close != expected { return none }
		level = .aligned
	}
	row := source.line_containing(open.start)?
	base := TypedLine.indent_of(source.content, row)
	current := line.indent.text(source.content)
	outer := base.text(source.content)
	wanted := style.indent(outer, current, level)?
	start := line.indent.start
	return Replacement.between(current, wanted, start) or { none }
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
