module transport

import strconv

type Header = string

fn (h Header) content_length(limit int) !int {
	mut length := ?int(none)
	mut content_type := false
	for line in h.split('\r\n') {
		name, value := Header.field(line)!
		if name == 'content-length' && length != none {
			return error('duplicate Content-Length')
		}
		if name == 'content-length' {
			length = Header.decimal(value, limit)!
			continue
		}
		if name != 'content-type' {
			continue
		}
		if content_type {
			return error('duplicate Content-Type')
		}
		Header.encoding(value)!
		content_type = true
	}
	return length or { return error('missing Content-Length') }
}

fn Header.field(line string) !(string, string) {
	colon := line.index(':') or { return error('invalid header field') }
	name := line[..colon]
	if !Header.is_token(name) {
		return error('invalid header name')
	}
	value := line[colon + 1..].trim(' \t')
	if value.contains('\r') || value.contains('\n') {
		return error('invalid header line ending')
	}
	return name.to_lower(), value
}

fn Header.decimal(text string, limit int) !int {
	if !text.is_int() || !text[0].is_digit() {
		return error('invalid Content-Length')
	}
	value := strconv.atoi64(text)!
	if value > limit { return error('frame body exceeds limit') }
	return int(value)
}

fn Header.encoding(text string) ! {
	parameters := text.split(';')
	media_type := parameters[0].trim_space().split_nth('/', 2)
	if media_type.len != 2 {
		return error('invalid Content-Type')
	}
	if !Header.is_token(media_type[0]) || !Header.is_token(media_type[1]) {
		return error('invalid media type')
	}
	mut charset := false
	for parameter in parameters[1..] {
		parts := parameter.split_nth('=', 2)
		if parts.len != 2 {
			return error('invalid Content-Type parameter')
		}
		if parts[0].trim_space().to_lower() != 'charset' {
			continue
		}
		value := parts[1].trim_space().to_lower()
		quoted := value.len > 1 && value[0] == `"` && value.ends_with('"')
		encoding := if quoted { value[1..value.len - 1] } else { value }
		if charset || encoding != 'utf-8' {
			return error('unsupported or duplicate charset')
		}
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
