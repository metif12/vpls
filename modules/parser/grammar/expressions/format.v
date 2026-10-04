module parser

import modules.syntax { Marker }
import modules.lexer { Lexed }

struct Format {
	input &Lexed
	end   int
mut:
	cursor int
	index  int
}

fn (mut f Format) valid() bool {
	for f.cursor < f.end && f.input.source[f.cursor].is_space() {
		f.cursor++
	}
	if f.cursor == f.end {
		return false
	}
	if f.input.source[f.cursor] in [`+`, `-`, ` `] {
		f.cursor++
	}
	if !f.number() {
		return false
	}
	if f.cursor < f.end && f.input.source[f.cursor] == `.` {
		f.cursor++
		start := f.cursor
		if !f.number() {
			return false
		}
		if start == f.cursor {
			return false
		}
	}
	if f.cursor == f.end {
		return true
	}
	letter := f.input.source[f.cursor]
	if !letter.is_letter() && letter != `_` {
		return false
	}
	f.cursor++
	return f.cursor == f.end
}

fn (mut f Format) number() bool {
	if f.cursor == f.end {
		return true
	}
	if f.input.source[f.cursor] == `0` {
		f.cursor++
	}
	if f.cursor == f.end {
		return true
	}
	if f.input.source[f.cursor] != `(` {
		for f.cursor < f.end && f.input.source[f.cursor].is_digit() {
			f.cursor++
		}
		return true
	}
	for f.input.token(f.index).start < f.cursor {
		f.index++
	}
	mut depth := 0
	for f.input.token(f.index).start < f.end {
		token := f.input.token(f.index)
		f.index++
		match token.kind {
			.left_paren { depth++ }
			.right_paren { depth-- }
			else {}
		}
		if depth == 0 {
			f.cursor = token.end
			return true
		}
	}
	return false
}

fn (mut p Parser) format_spec() Dispatch {
	marker := p.events.start()
	start := p.input.token(p.cursor).end
	mut index := p.cursor + 1
	mut depth := 0
	for p.input.kinds[index] != .eof {
		kind := p.input.kinds[index]
		if kind == .interpolation_end && depth == 0 {
			break
		}
		match kind {
			.interpolation_start { depth++ }
			.interpolation_end { depth-- }
			else {}
		}
		index++
	}
	end := p.input.token(index).start
	mut format := Format{
		input:  p.input
		cursor: start
		end:    end
		index:  p.cursor + 1
	}
	if !format.valid() {
		p.diagnostics << Diagnostic{.invalid_format, .eof, start, end}
	}
	p.bump()
	return p.queue(marker, Parser.format_parts)
}

fn (mut p Parser) format_parts(marker Marker) Dispatch {
	if p.current() in [.interpolation_end, .eof] {
		return p.complete(marker, .format_spec)
	}
	if p.current() == .left_paren {
		resume := Rule[Marker](Parser.format_parts)
		return p.call(p.events.start(), Parser.atom, marker, resume)
	}
	p.bump()
	return p.queue(marker, Parser.format_parts)
}
