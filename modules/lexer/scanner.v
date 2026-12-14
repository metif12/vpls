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

@[flag]
enum ByteClass as u8 {
	word
	decimal
	space
	line
}

fn ByteClass.table() [256]ByteClass {
	mut table := [256]ByteClass{}
	for i in 0 .. table.len {
		c := u8(i)
		if c.is_alnum() || c == `_` { table[i].set(.word) }
		if c.is_digit() || c == `_` { table[i].set(.decimal) }
		if c in [` `, `\t`, `\r`, `\n`] { table[i].set(.space) }
		if c !in [`\r`, `\n`] { table[i].set(.line) }
	}
	return table
}

const byte_classes = ByteClass.table()

enum Quoting {
	raw
	escaped
	interpolated
}

pub struct Scanner {
pub:
	source string @[required]
mut:
	offset      int
	frames      []Frame
	diagnostics []Diagnostic
}

pub fn (mut s Scanner) finish() []Diagnostic {
	for frame in s.frames {
		code := if frame.mode == .quoted {
			Code.unterminated_string
		} else {
			Code.unterminated_interpolation
		}
		s.diagnostics << Diagnostic{code, frame.start, s.source.len}
	}
	s.frames.clear()
	return s.diagnostics
}

fn (s &Scanner) peek(distance int) u8 {
	if distance >= s.source.len - s.offset {
		return 0
	}
	return s.source[s.offset + distance]
}

pub fn (mut s Scanner) next() ?Token {
	start := s.offset
	if start == s.source.len { return none }
	kind := s.scan()
	return Token{kind, start, s.offset}
}

fn (mut s Scanner) scan() Kind {
	if s.frames.len > 0 {
		frame := s.frames.last()
		if frame.mode == .quoted {
			return s.string_part(frame.quote)
		}
	}
	c := s.source[s.offset]
	match c {
		` `, `\t`, `\r`, `\n` {
			s.offset++
			s.skip(.space)
			return .whitespace
		}
		`a`...`z`, `A`...`Z`, `_` { return s.identifier() }
		`0`...`9` { return s.number() }
		`'`, `"` {
			frame := Frame{ mode: .quoted, start: s.offset, quote: c }
			s.frames << frame
			s.offset++
			return .string_start
		}
		`\`` { return s.literal(s.offset) }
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

fn (mut s Scanner) identifier() Kind {
	start := s.offset
	s.offset++
	s.skip(.word)
	word := s.source.substr_unsafe(start, s.offset)
	quote := s.peek(0)
	if quote !in [`'`, `"`] {
		return Kind.word(word)
	}
	if word in ['r', 'c'] { return s.literal(start) }
	if word == 'js' {
		frame := Frame{ mode: .quoted, start: start, quote: quote }
		s.frames << frame
		s.offset++
		return .string_start
	}
	return Kind.word(word)
}

@[direct_array_access; inline]
fn (mut s Scanner) skip(class ByteClass) {
	source := s.source
	mut offset := s.offset
	for offset < source.len {
		if !byte_classes[source[offset]].has(class) { break }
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
		s.offset += 2
		s.skip(.line)
		return .line_comment
	}
	start := s.offset
	s.offset += 2
	mut depth := 1
	for s.offset < s.source.len {
		tail := s.source.substr_unsafe(s.offset, s.source.len)
		next := tail.index_u8(`*`)
		if next < 0 {
			s.offset = s.source.len
			break
		}
		s.offset += next + 1
		if s.peek(0) == `/` {
			depth--
			s.offset++
			if depth == 0 { return .block_comment }
		} else if next > 0 && tail[next - 1] == `/` {
			depth++
		}
	}
	s.diagnostics << Diagnostic{.unterminated_comment, start, s.offset}
	return .block_comment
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
	s.skip(.line)
	return if shebang { .shebang } else { .directive }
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

fn (mut s Scanner) literal(start int) Kind {
	raw := s.source[start] == `r`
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
		s.skip(.word)
		return .number
	}
	s.offset++
	s.skip(.decimal)
	if !leading_dot && s.peek(0) == `.` {
		next := s.peek(1)
		fraction := next.is_digit() || next in [`e`, `E`]
		trailing := next in [0, ` `, `\t`, `\r`, `\n`, `,`, `;`, `)`, `]`, `}`]
		if fraction || trailing {
			s.offset++
			s.skip(.decimal)
		}
	}
	if s.peek(0) in [`e`, `E`] {
		s.offset++
		if s.peek(0) in [`+`, `-`] {
			s.offset++
		}
		s.skip(.decimal)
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
	for s.offset < s.source.len {
		branch := operator_table.branch[int(kind)]
		if branch == 0 { break }
		next := operator_table.next[branch - 1][s.source[s.offset]]
		if next == .eof { break }
		s.offset++
		kind = next
	}
	return kind
}
