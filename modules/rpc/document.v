module rpc

import json2
import encoding.utf8

pub type JsonValue = string

pub fn (v JsonValue) decode_string() !string {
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

const string_block = 16

enum CodeUnit {
	scalar
	high
	low
}

struct Document {
	Codec
	text string
mut:
	position int
	fields   Envelope
	unknown  ?map[string]bool
}

fn (mut d Document) value(depth int) ! {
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
		d.separator(`,`)!
	}
}

fn (mut d Document) member(depth int) ! {
	name := d.string()!
	d.whitespace()
	d.separator(`:`)!
	value := d.position
	d.value(depth + 1)!
	if depth != 0 { return }
	key := name.decode_string()!
	raw := JsonValue(d.text.substr_unsafe(value, d.position))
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

fn (mut d Document) string() !JsonValue {
	start := d.position
	if !d.take(`"`) { return error('expected a JSON string') }
	for {
		d.string_run()!
		if d.take(`"`) { break }
		if !d.take(`\\`) { return error('invalid JSON string') }
		d.escape()!
	}
	return JsonValue(d.text.substr_unsafe(start, d.position))
}

@[direct_array_access; inline]
fn (mut d Document) string_run() ! {
	mut end := d.position
	mut bytes := u8(0)
	for end <= d.text.len - string_block {
		mut special, mut block := u8(0), u8(0)
		for i in 0 .. string_block {
			ch := d.text[end + i]
			special |= u8(ch < 0x20) | u8(ch == `"`) | u8(ch == `\\`)
			block |= ch
		}
		if special != 0 { break }
		bytes |= block
		end += string_block
	}
	for end < d.text.len {
		ch := d.text[end]
		if ch < 0x20 || ch == `"` || ch == `\\` { break }
		bytes |= ch
		end++
	}
	if bytes >= 0x80 {
		run := d.text.substr_unsafe(d.position, end)
		if !utf8.validate_str(run) { return error('invalid UTF-8') }
	}
	d.position = end
}

fn (mut d Document) escape() ! {
	code := d.text[d.position] or { return error('truncated escape') }
	d.position++
	match code {
		`"`, `\\`, `/`, `b`, `f`, `n`, `r`, `t` { return }
		`u` {}
		else { return error('invalid JSON escape') }
	}
	match d.code_unit()! {
		.scalar { return }
		.low { return error('unpaired low surrogate') }
		.high { d.literal(r'\u')! }
	}
	if d.code_unit()! != .low {
		return error('unpaired high surrogate')
	}
}

fn (mut d Document) code_unit() !CodeUnit {
	if d.text.len - d.position < 4 { return error('short hex escape') }
	quad := d.text.substr_unsafe(d.position, d.position + 4)
	for digit in quad {
		if !digit.is_hex_digit() { return error('invalid hex digit') }
	}
	d.position += 4
	if quad[0] !in [`d`, `D`] { return .scalar }
	return match quad[1] {
		`8`, `9`, `a`, `b`, `A`, `B` { .high }
		`c`...`f`, `C`...`F` { .low }
		else { .scalar }
	}
}

fn (mut d Document) number() ! {
	d.take(`-`)
	if !d.take(`0`) { d.digits()! }
	if d.take(`.`) { d.digits()! }
	if d.peek() !in [`e`, `E`] { return }
	d.position++
	if d.peek() in [`+`, `-`] { d.position++ }
	d.digits()!
}

fn (mut d Document) digits() ! {
	start := d.position
	for d.peek().is_digit() { d.position++ }
	if start == d.position { return error('expected JSON digit') }
}

fn (mut d Document) literal(value string) ! {
	end := d.position + value.len
	if end > d.text.len || d.text.substr_unsafe(d.position, end) != value {
		return error('invalid JSON literal')
	}
	d.position = end
}

fn (mut d Document) separator(ch u8) ! {
	if !d.take(ch) { return error('unexpected JSON token') }
	d.whitespace()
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
