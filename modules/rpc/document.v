module rpc

import json2
import encoding.utf8

type JsonValue = string

fn (v JsonValue) decode_string() !string {
	if v.len < 2 || v[0] != `"` {
		return error('expected a JSON string')
	}
	source := string(v)
	if source.index_u8(`\\`) >= 0 {
		return json2.decode_standard[string](source, strict: true)
	}
	return source.substr_unsafe(1, source.len - 1)
}

struct Envelope {
mut:
	jsonrpc JsonValue
	id      JsonValue
	method  JsonValue
	params  JsonValue
	result  JsonValue
	error   JsonValue
	code    JsonValue
	message JsonValue
	data    JsonValue
}

struct Document {
	text      string
	max_depth int
mut:
	position int
	fields   Envelope
	unknown  ?map[string]bool
}

fn (mut d Document) parse() !Envelope {
	if d.max_depth <= 0 {
		return error('invalid JSON depth limit')
	}
	d.value(0)!
	d.whitespace()
	if d.position != d.text.len {
		return error('trailing JSON data')
	}
	return d.fields
}

fn (mut d Document) value(depth int) ! {
	d.whitespace()
	match d.peek() {
		`{`, `[` { d.container(depth)! }
		`"` { d.string()! }
		`-`, `0`...`9` { d.number()! }
		`t` { d.literal('true')! }
		`f` { d.literal('false')! }
		`n` { d.literal('null')! }
		else { return error('expected JSON value') }
	}
}

fn (mut d Document) container(depth int) ! {
	if depth >= d.max_depth { return error('JSON nesting exceeds limit') }
	object := d.peek() == `{`
	end := if object { u8(`}`) } else { u8(`]`) }
	d.position++
	d.whitespace()
	if d.take(end) { return }
	for {
		if object {
			d.member(depth)!
		} else {
			d.value(depth + 1)!
		}
		d.whitespace()
		if d.take(end) { return }
		d.expect(`,`)!
	}
}

fn (mut d Document) member(depth int) ! {
	start := d.string()!
	key := if depth == 0 {
		raw := JsonValue(d.text.substr_unsafe(start, d.position))
		raw.decode_string()!
	} else {
		''
	}
	d.expect(`:`)!
	d.whitespace()
	value_start := d.position
	d.value(depth + 1)!
	if depth != 0 {
		return
	}
	raw := JsonValue(d.text.substr_unsafe(value_start, d.position))
	$for field in Envelope.fields {
		known := key == field.name
		if known && d.fields.$(field.name) != '' {
			return error('duplicate message field')
		}
		if known {
			d.fields.$(field.name) = raw
			return
		}
	}
	if mut unknown := d.unknown {
		if key in unknown { return error('duplicate message field') }
		unknown[key] = true
	} else {
		d.unknown = {
			key: true
		}
	}
}

@[direct_array_access]
fn (mut d Document) string() !int {
	d.expect(`"`)!
	start := d.position - 1
	for d.position < d.text.len {
		at := json2.next_string_escape(d.text, d.position, true)
		if at == d.text.len { break }
		ch := d.text[at]
		if ch >= 0x80 {
			d.position = d.utf8_end(at)!
			continue
		}
		d.position = at + 1
		if ch == `"` { return start }
		if ch != `\\` { break }
		escape := d.peek()
		d.position++
		match escape {
			`u` { d.unicode_escape()! }
			`"`, `\\`, `/`, `b`, `f`, `n`, `r`, `t` {}
			else { return error('invalid JSON escape') }
		}
	}
	return error('unterminated JSON string')
}

fn (mut d Document) unicode_escape() ! {
	first := d.surrogate()!
	if first in [`c`, `d`, `e`, `f`] { return error('unpaired low surrogate') }
	if first !in [`8`, `9`, `a`, `b`] { return }
	d.literal('\\u')!
	if d.surrogate()! !in [`c`, `d`, `e`, `f`] {
		return error('unpaired high surrogate')
	}
}

fn (mut d Document) surrogate() !u8 {
	end := d.position + 4
	if end > d.text.len { return error('truncated Unicode escape') }
	quad := d.text.substr_unsafe(d.position, end)
	for digit in quad {
		if !digit.is_hex_digit() {
			return error('invalid Unicode escape')
		}
	}
	d.position = end
	return if quad[0] | 32 == `d` { quad[1] | 32 } else { u8(0) }
}

fn (mut d Document) number() ! {
	d.take(`-`)
	if !d.take(`0`) { d.digits()! }
	if d.take(`.`) { d.digits()! }
	if d.peek() !in [`e`, `E`] {
		return
	}
	d.position++
	if d.peek() in [`+`, `-`] {
		d.position++
	}
	d.digits()!
}

fn (mut d Document) digits() ! {
	start := d.position
	for d.peek().is_digit() {
		d.position++
	}
	if start == d.position {
		return error('expected JSON digit')
	}
}

fn (mut d Document) literal(value string) ! {
	end := d.position + value.len
	if end > d.text.len || d.text.substr_unsafe(d.position, end) != value {
		return error('invalid JSON literal')
	}
	d.position = end
}

fn (mut d Document) expect(ch u8) ! {
	d.whitespace()
	if !d.take(ch) {
		return error('unexpected JSON token')
	}
}

fn (mut d Document) take(ch u8) bool {
	if d.peek() != ch { return false }
	d.position++
	return true
}

fn (mut d Document) whitespace() {
	for d.peek() in [` `, `\t`, `\r`, `\n`] {
		d.position++
	}
}

fn (d &Document) peek() u8 {
	return if d.position < d.text.len { d.text[d.position] } else { u8(0) }
}

fn (d &Document) utf8_end(start int) !int {
	mut end := start + 1
	for end < d.text.len {
		if d.text[end] < 0x80 { break }
		end++
	}
	if !utf8.validate_str(d.text.substr_unsafe(start, end)) {
		return error('invalid UTF-8')
	}
	return end
}
