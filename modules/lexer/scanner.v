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

fn (mut s Scanner) significant() (int, Kind) {
	for s.offset < s.source.len {
		start := s.offset
		kind := s.next()
		if !kind.is_trivia() { return start, kind }
	}
	return s.offset, .eof
}

fn (mut s Scanner) next() Kind {
	if s.frames.len > 0 {
		frame := s.frames.last()
		if frame.mode == .quoted {
			return s.string_part(frame.quote)
		}
	}
	c := s.source[s.offset]
	match c {
		` `, `\t`, `\r`, `\n` { return s.whitespace() }
		`a`...`z`, `A`...`Z`, `_` { return s.identifier() }
		`0`...`9` { return s.number() }
		`'`, `"` {
			frame := Frame{ mode: .quoted, start: s.offset, quote: c }
			s.frames << frame
			s.offset++
			return .string_start
		}
		`\`` { return s.literal(s.offset, false) }
		`{`, `}` { return s.brace() }
		0xef, `.`, `@`, `/`, `#` {}
		else { return s.punctuation() }
	}
	if c == 0xef && s.offset == 0 && s.source.starts_with('\xef\xbb\xbf') {
		s.offset += 3
		return .bom
	}
	next := s.peek(1)
	if c == `.` && next.is_digit() { return s.number() }
	if c == `@` && next != `[` { return s.identifier() }
	if c == `/` && next in [`/`, `*`] { return s.comment() }
	if c == `#` && next != `[` { return s.hash() }
	return s.punctuation()
}

fn (mut s Scanner) whitespace() Kind {
	mut offset := s.offset + 1
	for offset < s.source.len {
		if s.source[offset] !in [` `, `\t`, `\r`, `\n`] {
			break
		}
		offset++
	}
	s.offset = offset
	return .whitespace
}

fn (mut s Scanner) identifier() Kind {
	start := s.offset
	s.offset++
	s.word_tail(false)
	word := s.source.substr_unsafe(start, s.offset)
	quote := s.peek(0)
	if quote !in [`'`, `"`] {
		return Kind.word(word)
	}
	if word in ['r', 'c'] { return s.literal(start, word == 'r') }
	if word == 'js' {
		frame := Frame{ mode: .quoted, start: start, quote: quote }
		s.frames << frame
		s.offset++
		return .string_start
	}
	return Kind.word(word)
}

const word_bytes = Scanner.word_bytes()

fn Scanner.word_bytes() [256]u8 {
	mut classes := [256]u8{}
	for i in 0 .. classes.len {
		c := u8(i)
		classes[i] = u8(c.is_alnum() || c == `_`) + u8(c.is_digit() || c == `_`)
	}
	return classes
}

@[direct_array_access; inline]
fn (mut s Scanner) word_tail(decimal bool) {
	content := s.source
	mut offset := s.offset
	for offset < content.len {
		if word_bytes[content[offset]] <= u8(decimal) { break }
		offset++
	}
	s.offset = offset
}

fn (mut s Scanner) brace() Kind {
	c := s.source[s.offset]
	s.offset++
	kind := match c {
		`{` { Kind.left_brace }
		else { Kind.right_brace }
	}
	if s.frames.len == 0 {
		return kind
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
	return kind
}

fn (mut s Scanner) comment() Kind {
	if s.peek(1) == `/` {
		s.line_end()
		return .line_comment
	}
	start := s.offset
	s.offset += 2
	mut depth := 1
	for s.offset < s.source.len {
		c := s.source[s.offset]
		next := s.peek(1)
		opens := c == `/` && next == `*` && s.peek(2) != `/`
		if opens {
			depth++
			s.offset += 2
			continue
		}
		if c != `*` || next != `/` {
			s.offset++
			continue
		}
		depth--
		s.offset += 2
		if depth == 0 {
			return .block_comment
		}
	}
	s.diagnostics << Diagnostic{.unterminated_comment, start, s.offset}
	return .block_comment
}

fn (mut s Scanner) line_end() {
	mut offset := s.offset
	for offset < s.source.len {
		if s.source[offset] in [`\r`, `\n`] {
			break
		}
		offset++
	}
	s.offset = offset
}

fn (mut s Scanner) hash() Kind {
	start := s.offset
	mut before := start
	for before > 0 && s.source[before - 1] in [` `, `\t`] {
		before--
	}
	prefix := if before > 0 { s.source[before - 1] } else { u8(10) }
	inline := prefix !in [`\r`, `\n`]
	numeric := s.peek(1).is_digit() || s.peek(1) == `-`
	if (inline && numeric) || prefix in [`,`, `[`] {
		s.offset++
		return .hash
	}
	leading := match start {
		0 { true }
		3 { s.source.starts_with('\xef\xbb\xbf') }
		else { false }
	}
	shebang := leading && s.peek(1) == `!`
	s.line_end()
	return if shebang { .shebang } else { .directive }
}

enum Quoting {
	raw
	escaped
	interpolated
}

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
	s.quoted_end(quote, .interpolated)
	return .string_text
}

fn (mut s Scanner) literal(start int, raw bool) Kind {
	quote := s.source[s.offset]
	s.offset++
	mode := if raw { Quoting.raw } else { .escaped }
	s.quoted_end(quote, mode)
	kind := if raw { Kind.raw_string } else { Kind.character }
	if s.offset < s.source.len {
		s.offset++
		return kind
	}
	code := match mode {
		.raw { Code.unterminated_string }
		else { Code.unterminated_character }
	}
	s.diagnostics << Diagnostic{code, start, s.offset}
	return kind
}

fn (mut s Scanner) quoted_end(quote u8, mode Quoting) {
	source := s.source
	for s.offset < source.len {
		limit := s.offset + int_min(4096, source.len - s.offset)
		block := source.substr_unsafe(s.offset, limit)
		closing := block.index_u8(quote)
		length := if closing < 0 { block.len } else { closing }
		part := block.substr_unsafe(0, length)
		marker := mode != .raw && part.index_u8(`\\`) >= 0
		dollar := mode == .interpolated && part.index_u8(`$`) >= 0
		end := s.offset + length
		if !marker && !dollar { s.offset = end }
		if s.offset < end && s.quoted_content(end, mode) { return }
		if closing >= 0 && s.offset == end { return }
	}
}

fn (mut s Scanner) quoted_content(end int, mode Quoting) bool {
	for s.offset < end {
		ch := s.source[s.offset]
		if ch == `$` && mode == .interpolated && s.peek(1) == `{` {
			return true
		}
		s.offset++
		s.offset += int(ch == `\\` && s.offset < s.source.len)
	}
	return false
}

fn (mut s Scanner) number() Kind {
	leading_dot := s.peek(0) == `.`
	prefix := s.peek(1)
	if s.peek(0) == `0` && prefix in [`b`, `B`, `o`, `O`, `x`, `X`] {
		s.offset += 2
		s.word_tail(false)
		return .number
	}
	if leading_dot {
		s.offset++
	}
	s.word_tail(true)
	if !leading_dot && s.peek(0) == `.` {
		next := s.peek(1)
		fraction := next.is_digit() || next in [`e`, `E`]
		trailing := next in [0, ` `, `\t`, `\r`, `\n`, `,`, `;`, `)`, `]`, `}`]
		if fraction || trailing {
			s.offset++
			s.word_tail(true)
		}
	}
	if s.peek(0) in [`e`, `E`] {
		s.offset++
		if s.peek(0) in [`+`, `-`] {
			s.offset++
		}
		s.word_tail(true)
	}
	return .number
}

fn (mut s Scanner) punctuation() Kind {
	start := s.offset
	byte := s.source[start]
	s.offset++
	mut kind := operator_table.start[byte]
	if kind == .eof {
		for s.offset < s.source.len && s.source[s.offset] & 0xc0 == 0x80 {
			s.offset++
		}
		s.diagnostics << Diagnostic{.unexpected_character, start, s.offset}
		return .invalid
	}
	for operator_table.extended[int(kind)] && s.offset < s.source.len {
		column := operator_table.column[s.source[s.offset]]
		next := operator_table.next[int(kind) * operator_table.width + column]
		if next == .eof { break }
		s.offset++
		kind = next
	}
	return kind
}
