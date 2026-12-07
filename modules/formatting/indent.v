module formatting

import modules.hir { Span }
import modules.lexer { Kind, Scanner }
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

pub fn (mut ctx IndentCursor) edit(line TypedLine, style IndentStyle,
	control Control) ?Replacement {
	source := line.source
	prefix := source.content.substr_unsafe(0, line.indent.start)
	if !ctx.advance(prefix, control) { return none }
	open := ctx.opens[ctx.opens.len - 1] or { return none }
	if open.close in [.string_end, .interpolation_end] { return none }
	if expected := line.closer {
		if open.close != expected { return none }
	}
	row := source.line_containing(open.start)?
	base := TypedLine.indent_of(source.content, row)
	current := line.indent.text(source.content)
	outer := base.text(source.content)
	wanted := style.indent(outer, current, line.closer == none)?
	return Replacement.between(current, wanted, line.indent.start) or { none }
}

const max_indent_growth = 64 * 1024

pub struct IndentStyle {
pub:
	tab_size u32 @[required]
	spaces   bool
}

fn (s IndentStyle) columns(indent string) i64 {
	mut columns := i64(0)
	for byte in indent {
		if byte == `\t` {
			columns += s.tab_size - columns % s.tab_size
		} else {
			columns++
		}
	}
	return columns
}

fn (s IndentStyle) indent(base string, current string, nested bool) ?string {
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
