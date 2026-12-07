module lexer

import modules.task { Control }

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

pub fn (issue Diagnostic) message() string {
	return match issue.code {
		.unexpected_character { 'unexpected character' }
		.unterminated_comment { 'unterminated block comment' }
		.unterminated_string { 'unterminated string literal' }
		.unterminated_character { 'unterminated character literal' }
		.unterminated_interpolation { 'unterminated string interpolation' }
	}
}

type TokenOffsets = []int | []u32

@[heap; noinit]
pub struct Lexed {
	offsets TokenOffsets = []u32{}
pub:
	source      string
	kinds       []Kind
	diagnostics []Diagnostic
	control     Control
}

pub fn Lexed.new(source string, control Control) &Lexed {
	mut buffer := TokenBuffer{}
	return buffer.scan(source, control)
}

@[inline]
pub fn (l &Lexed) token(index int) Token {
	if index < 0 || index >= l.kinds.len {
		panic('token index outside input')
	}
	unsafe {
		kind := l.kinds[index]
		start, end := match l.offsets {
			[]u32 { int(l.offsets[index]), int(l.offsets[index + 1]) }
			[]int { l.offsets[index], l.offsets[index + 1] }
		}
		return Token{kind, start, end}
	}
}

pub fn Lexed.leading(source string, accepts fn (Kind) bool,
	control Control) !int {
	mut scan := Scanner{ source: source }
	for step := 0; ; step++ {
		control.poll(step)!
		token := scan.next() or { break }
		if !accepts(token.kind) { return token.start }
	}
	return source.len
}

pub fn Lexed.has_keyword(source string, word string, from int,
	control Control) !bool {
	mut at := Identifier.find(source, word, from) or { return false }
	mut scan := Scanner{ source: source, offset: from }
	kind := Kind.word(word)
	for step := 0; scan.offset < source.len; step++ {
		control.poll(step)!
		token := scan.scan()
		if scan.offset <= at { continue }
		if token == kind { return true }
		at = Identifier.find(source, word, scan.offset) or { return false }
	}
	return false
}

pub const empty_input = Lexed.new('')

pub struct TokenBuffer {
mut:
	kinds   []Kind
	offsets TokenOffsets = []u32{}
}

pub fn (b &TokenBuffer) capacity() uint {
	offsets := match b.offsets {
		[]u32 { uint(b.offsets.cap) * sizeof(u32) }
		[]int { uint(b.offsets.cap) * sizeof(int) }
	}
	return uint(b.kinds.cap) * sizeof(Kind) + offsets
}

pub fn (mut b TokenBuffer) with_tokens[T, R](source string, control Control,
	mut reader R) !T {
	return reader.parse[T](b.scan(source, control))
}

fn (mut b TokenBuffer) scan(source string, control Control) &Lexed {
	return if u64(source.len) > u64(max_u32) {
		b.lex[int](source, control)
	} else {
		b.lex[u32](source, control)
	}
}

@[direct_array_access]
fn (mut b TokenBuffer) lex[T](source string, control Control) &Lexed {
	mut scanner := Scanner{ source: source }
	mut kinds := b.kinds
	mut offsets := if b.offsets is []T { b.offsets } else { []T{} }
	kinds.clear()
	offsets.clear()
	mut kind_buffer := [256]Kind{}
	mut offset_buffer := [256]T{}
	for scanner.offset < source.len {
		if control.checkpoint(kinds.len) {
			break
		}
		mut length := 0
		for length < kind_buffer.len && scanner.offset < source.len {
			offset_buffer[length] = T(scanner.offset)
			kind_buffer[length] = scanner.scan()
			length++
		}
		unsafe {
			kinds.push_many(&kind_buffer[0], length)
			offsets.push_many(&offset_buffer[0], length)
		}
	}
	kinds << .eof
	offsets << T(source.len)
	offsets << T(source.len)
	b.kinds = kinds
	b.offsets = TokenOffsets(offsets)
	return &Lexed{b.offsets, source, kinds, scanner.finish(), control}
}
