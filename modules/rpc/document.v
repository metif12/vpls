module rpc

import encoding.utf8
import json2

struct Document {
	text      string
	max_depth int
mut:
	position int
	fields   map[string]string
}

fn (mut d Document) parse() !map[string]string {
	if d.max_depth <= 0 || !utf8.validate_str(d.text) {
		return error('invalid JSON input or depth limit')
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
		`{`, `[` {
			if depth >= d.max_depth {
				return error('JSON nesting exceeds limit')
			}
			d.container(depth)!
		}
		`"` { d.string()! }
		`-`, `0`...`9` { d.number()! }
		`t` { d.literal('true')! }
		`f` { d.literal('false')! }
		`n` { d.literal('null')! }
		else { return error('expected JSON value') }
	}
}

fn (mut d Document) container(depth int) ! {
	object := d.peek() == `{`
	end := if object { u8(`}`) } else { u8(`]`) }
	d.position++
	d.whitespace()
	if d.peek() == end {
		d.position++
		return
	}
	for {
		if object {
			d.member(depth)!
		} else {
			d.value(depth + 1)!
		}
		d.whitespace()
		if d.peek() == end {
			d.position++
			return
		}
		d.expect(`,`)!
	}
}

fn (mut d Document) member(depth int) ! {
	start := d.position
	d.string()!
	key := if depth == 0 {
		json2.decode[string](d.text[start..d.position])!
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
	if key in d.fields {
		return error('duplicate message field')
	}
	d.fields[key] = d.text[value_start..d.position]
}

fn (mut d Document) string() ! {
	d.expect(`"`)!
	for d.position < d.text.len {
		ch := d.text[d.position]
		d.position++
		if ch == `"` {
			return
		}
		if ch < 32 {
			return error('unescaped control character')
		}
		if ch != `\\` {
			continue
		}
		escape := d.peek()
		d.position++
		if escape == `u` {
			d.unicode_escape()!
			continue
		}
		if escape !in [`"`, `\\`, `/`, `b`, `f`, `n`, `r`, `t`] {
			return error('invalid JSON escape')
		}
	}
	return error('unterminated JSON string')
}

fn (mut d Document) unicode_escape() ! {
	first := d.hex_quad()!
	if first >= 0xdc00 && first <= 0xdfff {
		return error('unpaired low surrogate')
	}
	if first < 0xd800 || first > 0xdbff {
		return
	}
	d.literal('\\u')!
	second := d.hex_quad()!
	if second < 0xdc00 || second > 0xdfff {
		return error('unpaired high surrogate')
	}
}

fn (mut d Document) hex_quad() !u32 {
	mut value := u32(0)
	for _ in 0 .. 4 {
		ch := d.peek()
		digit := match ch {
			`0`...`9` { u32(ch - `0`) }
			`a`...`f` { u32(ch - `a` + 10) }
			`A`...`F` { u32(ch - `A` + 10) }
			else { return error('invalid Unicode escape') }
		}
		value = value * 16 + digit
		d.position++
	}
	return value
}

fn (mut d Document) number() ! {
	if d.peek() == `-` {
		d.position++
	}
	if d.peek() == `0` {
		d.position++
	} else {
		d.digits()!
	}
	if d.peek() == `.` {
		d.position++
		d.digits()!
	}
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
	if end > d.text.len || d.text[d.position..end] != value {
		return error('invalid JSON literal')
	}
	d.position = end
}

fn (mut d Document) expect(ch u8) ! {
	d.whitespace()
	if d.peek() != ch {
		return error('unexpected JSON token')
	}
	d.position++
}

fn (mut d Document) whitespace() {
	for d.peek() in [` `, `\t`, `\r`, `\n`] {
		d.position++
	}
}

fn (d &Document) peek() u8 {
	return if d.position < d.text.len { d.text[d.position] } else { u8(0) }
}
