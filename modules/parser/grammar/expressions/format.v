module parser

import modules.syntax { Marker }

struct Format {
	end int
mut:
	cursor int
	index  int
}

fn (mut f Format) valid(mut cursor TokenCursor) bool {
	text := cursor.input.source
	for f.cursor < f.end {
		if !text[f.cursor].is_space() { break }
		f.cursor++
	}
	if f.cursor == f.end { return false }
	mut flags := u8(0)
	for f.cursor < f.end {
		slot := '+-0'.index_u8(text[f.cursor])
		if slot < 0 { break }
		flag := u8(1) << slot
		if flags & flag != 0 { break }
		flags |= flag
		f.cursor++
	}
	if !f.number(mut cursor) { return false }
	if f.cursor < f.end && text[f.cursor] == `.` {
		f.cursor++
		start := f.cursor
		if !f.number(mut cursor) || f.cursor == start { return false }
	}
	if f.cursor == f.end { return true }
	typ := text[f.cursor]
	return f.cursor + 1 == f.end && (typ.is_letter() || typ == `_`)
}

fn (mut f Format) number(mut cursor TokenCursor) bool {
	text := cursor.input.source
	if f.cursor < f.end && text[f.cursor] == `0` { f.cursor++ }
	if f.cursor < f.end && text[f.cursor] == `(` {
		for cursor.input.token(f.index).start < f.cursor { f.index++ }
		f.index = cursor.paired(f.index, .left_paren)
		token := cursor.input.token(f.index)
		f.cursor = token.end
		return token.kind == .right_paren && f.cursor <= f.end
	}
	for f.cursor < f.end && text[f.cursor].is_digit() { f.cursor++ }
	return true
}

fn (mut p Parser) format_spec() Dispatch {
	marker := p.builder.start()
	start := p.input.token(p.cursor).end
	index := p.paired(p.cursor, .interpolation_start)
	end := p.input.token(index).start
	mut format := Format{
		cursor: start
		end:    end
		index:  p.cursor + 1
	}
	if !format.valid(mut p.TokenCursor) {
		p.diagnostics << Diagnostic{.invalid_format, .eof, start, end}
	}
	p.bump()
	return Invocation[syntax.Marker]{marker, Parser.format_parts}
}

fn (mut p Parser) format_parts(marker Marker) Dispatch {
	if p.current() in [.interpolation_end, .eof] {
		return p.complete(marker, .format_spec)
	}
	if p.current() == .left_paren {
		resume := Rule[Marker](Parser.format_parts)
		group := Invocation[syntax.Marker]{p.builder.start(), Parser.group}
		return p.then(group, marker, resume)
	}
	p.bump()
	return Invocation[syntax.Marker]{marker, Parser.format_parts}
}
