module lexer

import math.bits

const byte_lanes = u64(0x0101010101010101)
const low_bits = u64(0x7f7f7f7f7f7f7f7f)

@[noinit]
pub struct Identifier {
pub:
	text string
	name string
}

pub fn Identifier.new(text string) !Identifier {
	name := Identifier.unescape(text)
	escaped := name.len != text.len
	if name.len == 0 || name == '_' || name.starts_with('__') {
		return error('expected a nonreserved identifier')
	}
	if !name.is_identifier() { return error('expected an identifier') }
	keyword := Kind.word(name).is_keyword()
	if escaped != keyword {
		return error('only keywords require an identifier escape')
	}
	return Identifier{text, name}
}

pub fn Identifier.escape(name string) string {
	if Kind.word(name).is_keyword() { return '@' + name }
	return name
}

pub fn Identifier.unescape(text string) string {
	return if text.starts_with('@') {
		text.substr_unsafe(1, text.len)
	} else {
		text
	}
}

pub fn Identifier.find(source string, name string, from int) ?int {
	limit := source.len - name.len
	if from < 0 || from > limit { return none }
	if name == '' { return from }
	if !name.is_identifier() { return source.index_after(name, from) }
	mut start := from
	for start <= limit {
		at := Identifier.candidate(source, name, start)?
		start = at + 1
		end := at + name.len
		after := if end < source.len { source[end] } else { u8(0) }
		if byte_classes[after].has(.word) { continue }
		if source.substr_unsafe(at, end) == name { return at }
	}
	return none
}

@[inline]
fn Identifier.candidate(source string, name string, from int) ?int {
	last := name.len - 1
	if last == 0 { return source.index_after(name, from) }
	first_byte := byte_lanes * name[0]
	last_byte := byte_lanes * name[last]
	limit := source.len - last - 8
	mut pos := from
	for ; pos <= limit; pos += 8 {
		left := Identifier.mask(source, pos, first_byte)
		right := Identifier.mask(source, pos + last, last_byte)
		hits := left & right
		if hits != 0 { return pos + bits.trailing_zeros_64(hits) / 8 }
	}
	return source.index_after(name, pos)
}

@[direct_array_access; inline]
fn Identifier.mask(source string, start int, pattern u64) u64 {
	mut word := u64(0)
	for i in 0 .. 8 { word |= u64(source[start + i]) << u32(8 * i) }
	diff := word ^ pattern
	return ~(((diff & low_bits) + low_bits) | diff | low_bits)
}
