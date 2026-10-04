module lexer

enum Mode {
	quoted
	interpolation
}

struct Frame {
	mode  Mode
	start int
	quote u8
mut:
	braces int
}

struct Scanner {
	source string
mut:
	offset      int
	frames      []Frame
	diagnostics []Diagnostic
}

fn (s &Scanner) peek(distance int) u8 {
	if distance >= s.source.len - s.offset {
		return 0
	}
	return s.source[s.offset + distance]
}

fn (mut s Scanner) next() Kind {
	if s.frames.len > 0 {
		frame := s.frames.last()
		if frame.mode == .quoted {
			return s.string_part(frame.quote)
		}
	}
	c := s.source[s.offset]
	if c in [` `, `\t`, `\r`, `\n`] {
		for s.offset < s.source.len {
			if s.source[s.offset] !in [` `, `\t`, `\r`, `\n`] {
				break
			}
			s.offset++
		}
		return .whitespace
	}
	if c.is_digit() || (c == `.` && s.peek(1).is_digit()) {
		return s.number()
	}
	if c.is_letter() || c == `_` || (c == `@` && s.peek(1) != `[`) {
		return s.identifier()
	}
	if c in [`'`, `"`] {
		s.frames << Frame{ mode: .quoted, start: s.offset, quote: c }
		s.offset++
		return .string_start
	}
	if c == `\`` {
		return s.literal(s.offset, false)
	}
	if c == `/` && s.peek(1) in [`/`, `*`] {
		return s.comment()
	}
	if c == `#` && s.peek(1) != `[` {
		return s.directive()
	}
	if c in [`{`, `}`] {
		return s.brace()
	}
	if s.offset == 0 && s.source.starts_with('\xef\xbb\xbf') {
		s.offset += 3
		return .bom
	}
	return s.punctuation()
}

fn (mut s Scanner) identifier() Kind {
	start := s.offset
	s.offset++
	s.word_tail()
	word := unsafe { s.source.substr_unsafe(start, s.offset) }
	if s.peek(0) !in [`'`, `"`] {
		return Kind.word(word)
	}
	if word in ['r', 'c'] {
		return s.literal(start, word == 'r')
	}
	if word == 'js' {
		s.frames << Frame{ mode: .quoted, start: start, quote: s.peek(0) }
		s.offset++
		return .string_start
	}
	return Kind.word(word)
}

@[inline]
fn (mut s Scanner) word_tail() {
	for s.offset < s.source.len {
		c := s.source[s.offset]
		if !c.is_alnum() && c != `_` {
			break
		}
		s.offset++
	}
}

fn (mut s Scanner) brace() Kind {
	c := s.source[s.offset]
	s.offset++
	if s.frames.len == 0 {
		return if c == `{` { .left_brace } else { .right_brace }
	}
	index := s.frames.len - 1
	if c == `{` {
		s.frames[index].braces++
	} else if s.frames[index].braces > 0 {
		s.frames[index].braces--
	} else {
		s.frames.delete_last()
		return .interpolation_end
	}
	return if c == `{` { .left_brace } else { .right_brace }
}

fn (mut s Scanner) comment() Kind {
	start := s.offset
	line := s.peek(1) == `/`
	s.offset += 2
	if line {
		for s.offset < s.source.len && s.peek(0) !in [`\r`, `\n`] {
			s.offset++
		}
		return .line_comment
	}
	mut depth := 1
	for s.offset < s.source.len {
		c := s.source[s.offset]
		next := s.peek(1)
		opens := c == `/` && next == `*` && s.peek(2) != `/`
		if opens {
			depth++
			s.offset += 2
		} else if c == `*` && next == `/` {
			depth--
			s.offset += 2
			if depth == 0 {
				return .block_comment
			}
		} else {
			s.offset++
		}
	}
	s.diagnostics << Diagnostic{.unterminated_comment, start, s.offset}
	return .block_comment
}

fn (mut s Scanner) directive() Kind {
	start := s.offset
	leading := match start {
		0 { true }
		3 { s.source.starts_with('\xef\xbb\xbf') }
		else { false }
	}
	shebang := leading && s.peek(1) == `!`
	for s.offset < s.source.len && s.peek(0) !in [`\r`, `\n`] {
		s.offset++
	}
	return if shebang { .shebang } else { .directive }
}
