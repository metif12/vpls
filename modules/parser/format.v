module parser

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

fn (mut p Parser) format_parts(marker int) {
	if p.current() in [.interpolation_end, .eof] {
		p.complete(marker, .format_spec)
		return
	}
	p.tasks << Task{ step: .format_parts, marker: marker }
	if p.current() == .left_paren {
		p.atom(p.start())
		return
	}
	p.bump()
}
