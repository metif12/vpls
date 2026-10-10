module lexer

@[heap; noinit]
pub struct Lexed {
	offsets []int
pub:
	source      string
	kinds       []Kind
	diagnostics []Diagnostic
}

pub struct Token {
pub:
	kind  Kind
	start int
	end   int
}

pub enum Code {
	unexpected_character
	unterminated_comment
	unterminated_string
	unterminated_character
	unterminated_interpolation
}

pub struct Diagnostic {
pub:
	code  Code
	start int
	end   int
}

pub fn Lexed.new(source string) &Lexed {
	mut scanner := Scanner{ source: source }
	mut kinds := []Kind{}
	mut offsets := []int{}
	for scanner.offset < source.len {
		offsets << scanner.offset
		kinds << scanner.next()
	}
	for frame in scanner.frames {
		code := if frame.mode == .quoted {
			Code.unterminated_string
		} else {
			Code.unterminated_interpolation
		}
		scanner.diagnostics << Diagnostic{code, frame.start, source.len}
	}
	kinds << .eof
	offsets << source.len
	offsets << source.len
	return &Lexed{offsets, source, kinds, scanner.diagnostics}
}

pub fn (l &Lexed) token(index int) Token {
	if index < 0 || index >= l.kinds.len {
		panic('token index outside input')
	}
	unsafe {
		return Token{l.kinds[index], l.offsets[index], l.offsets[index + 1]}
	}
}

pub fn Lexed.leading(source string) int {
	mut scanner := Scanner{ source: source }
	for scanner.offset < source.len {
		start := scanner.offset
		if !scanner.next().is_trivia() { return start }
	}
	return source.len
}
