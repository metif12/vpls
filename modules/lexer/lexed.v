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

pub fn (l &Lexed) closing(start int, opening Kind) int {
	end := opening.closer() or { panic('expected an opening token') }
	mut depth := 1
	for slot in start .. l.kinds.len {
		kind := l.kinds[slot]
		bracket := end == .right_bracket && kind.is_bracket()
		nested := kind == opening || bracket
		depth += int(nested) - int(kind == end)
		if depth == 0 { return slot }
	}
	return l.kinds.len - 1
}

pub fn Lexed.selects(source string, name string, control Control) !bool {
	mut scanner := Scanner{ source: source }
	mut selector := false
	mut steps := 0
	for scanner.offset < source.len {
		if control.checkpoint(steps) {
			return error('request cancelled')
		}
		start, kind := scanner.significant()
		steps++
		member := selector && kind.is_word()
		selector = kind == .dot
		if !member { continue }
		word := source.substr_unsafe(start, scanner.offset)
		if Identifier.unescape(word) == name { return true }
	}
	control.check()!
	return false
}

pub fn Lexed.after_module(source string) int {
	mut scanner := Scanner{ source: source }
	_, header := scanner.significant()
	if header != .kw_module { return 0 }
	_, name := scanner.significant()
	return if name == .identifier { scanner.offset } else { 0 }
}

pub fn Lexed.leading(source string) int {
	mut scanner := Scanner{ source: source }
	start, _ := scanner.significant()
	return start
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
	return reader.parse(b.scan(source, control))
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
			kind_buffer[length] = scanner.next()
			length++
		}
		unsafe {
			kinds.push_many(&kind_buffer[0], length)
			offsets.push_many(&offset_buffer[0], length)
		}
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
	offsets << T(source.len)
	offsets << T(source.len)
	b.kinds = kinds
	b.offsets = TokenOffsets(offsets)
	return &Lexed{b.offsets, source, kinds, scanner.diagnostics, control}
}
