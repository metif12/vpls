module transport

import strconv
import strings { equal_fold }

struct Header {
mut:
	length ?int
	typed  bool
}

fn (mut h Header) accept(line string, limit int) ! {
	colon := line.index_u8(`:`)
	if colon < 0 { return error('invalid header field') }
	name := line.substr_unsafe(0, colon)
	if !Header.is_token(name) { return error('invalid header name') }
	value := line.substr_unsafe(colon + 1, line.len).trim(' \t')
	if equal_fold(name, 'content-type') {
		if h.typed { return error('duplicate Content-Type') }
		Header.encoding(value)!
		h.typed = true
		return
	}
	if !equal_fold(name, 'content-length') { return }
	if h.length != none { return error('duplicate Content-Length') }
	if !value.is_int() || !value[0].is_digit() {
		return error('invalid Content-Length')
	}
	length := strconv.atoi64(value)!
	if length > limit { return error('frame body exceeds limit') }
	h.length = int(length)
}

fn Header.encoding(text string) ! {
	parameters := text.split(';')
	media, subtype := parameters[0].trim_space().split_once('/') or {
		return error('invalid Content-Type')
	}
	if !Header.is_token(media) || !Header.is_token(subtype) {
		return error('invalid media type')
	}
	mut charset := false
	for parameter in parameters[1..] {
		key, raw := parameter.split_once('=') or {
			return error('invalid Content-Type parameter')
		}
		if !equal_fold(key.trim_space(), 'charset') { continue }
		value := raw.trim_space()
		utf8 := equal_fold(value, 'utf-8') || equal_fold(value, '"utf-8"')
		if charset || !utf8 { return error('invalid charset') }
		charset = true
	}
}

fn Header.is_token(text string) bool {
	punctuation := "!#$%&'*+-.^_`|~"
	if text.len == 0 { return false }
	for byte in text {
		if byte.is_alnum() { continue }
		if !punctuation.contains_u8(byte) { return false }
	}
	return true
}
