module lexer

fn (mut s Scanner) string_part(quote u8) Kind {
	start := s.offset
	if s.peek(0) == quote {
		s.offset++
		s.frames.delete_last()
		return .string_end
	}
	if s.peek(0) == `$` && s.peek(1) == `{` {
		s.frames << Frame{ mode: .interpolation, start: start }
		s.offset += 2
		return .interpolation_start
	}
	for s.offset < s.source.len {
		c := s.source[s.offset]
		if c == quote || (c == `$` && s.peek(1) == `{`) {
			break
		}
		s.offset++
		if c == `\\` && s.offset < s.source.len {
			s.offset++
		}
	}
	return .string_text
}

fn (mut s Scanner) literal(start int, raw bool) Kind {
	quote := s.source[s.offset]
	s.offset++
	kind := if raw { Kind.raw_string } else { Kind.character }
	for s.offset < s.source.len {
		c := s.source[s.offset]
		s.offset++
		if c == quote {
			return kind
		}
		if c == `\\` && !raw && s.offset < s.source.len {
			s.offset++
		}
	}
	code := if raw { Code.unterminated_string } else { Code.unterminated_character }
	s.diagnostics << Diagnostic{code, start, s.offset}
	return kind
}

fn (mut s Scanner) number() Kind {
	leading_dot := s.peek(0) == `.`
	prefix := s.peek(1)
	if s.peek(0) == `0` && prefix in [`b`, `B`, `o`, `O`, `x`, `X`] {
		s.offset += 2
		s.word_tail()
		return .number
	}
	if leading_dot {
		s.offset++
	}
	s.decimal_digits()
	if !leading_dot && s.peek(0) == `.` {
		next := s.peek(1)
		fraction := next.is_digit() || next in [`e`, `E`]
		trailing := next in [0, ` `, `\t`, `\r`, `\n`, `,`, `;`, `)`, `]`, `}`]
		if fraction || trailing {
			s.offset++
			s.decimal_digits()
		}
	}
	if s.peek(0) in [`e`, `E`] {
		s.offset++
		if s.peek(0) in [`+`, `-`] {
			s.offset++
		}
		s.decimal_digits()
	}
	return .number
}

fn (mut s Scanner) decimal_digits() {
	for s.offset < s.source.len {
		c := s.source[s.offset]
		if !c.is_digit() && c != `_` {
			break
		}
		s.offset++
	}
}
