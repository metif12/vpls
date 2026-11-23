module lsp

import strings
import modules.rpc { Payload }
import modules.text { Change }
import json2

pub type TokenParams = DocumentParams

pub struct TokenRangeParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	range         InputRange         @[required]
}

pub struct TokenDeltaParams {
pub:
	text_document      DocumentIdentifier @[json: 'textDocument'; required]
	previous_result_id string             @[json: 'previousResultId'; required]
}

pub struct TokenWriter {
mut:
	buffer strings.Builder
}

pub fn (mut w TokenWriter) number(value u32) {
	w.buffer.write_u8(`,`)
	if value < 10 {
		w.buffer.write_u8(`0` + u8(value))
	} else {
		w.buffer.write_u_decimal(value)
	}
}

pub fn (mut w TokenWriter) finish() TokenData {
	return TokenData{w.buffer.str()}
}

@[noinit]
pub struct TokenData {
pub:
	text string
}

fn (d TokenData) payload(prefix string, suffix string) Payload {
	first := int(d.text.len > 0)
	values := d.text.substr_unsafe(first, d.text.len)
	return Payload.fragments(prefix, values, suffix)
}

pub fn (d TokenData) full(id ?string) Payload {
	value := id or { return d.payload('{"data":[', ']}') }
	return d.payload('{"resultId":' + json2.encode(value) + ',"data":[', ']}')
}

fn (d TokenData) boundary(at int) bool {
	return at == d.text.len || d.text[at] == `,`
}

pub fn (d TokenData) delta(id string, previous TokenData) Payload {
	header := '{"resultId":' + json2.encode(id) + ',"edits":['
	if d == previous { return Payload.fragments(header, ']}') }
	old, current := previous.text, d.text
	change := Change.between(old, current)
	mut start := change.start
	for !previous.boundary(start) || !d.boundary(start) {
		start--
	}
	mut left, mut right := change.before, change.after
	for left > start && right > start {
		if old[left - 1] != current[right - 1] { break }
		left--
		right--
	}
	for !previous.boundary(left) || !d.boundary(right) {
		left++
		right++
	}
	index := old.substr_unsafe(0, start).count(',')
	deleted := old.substr_unsafe(start, left).count(',')
	insert := TokenData{current.substr_unsafe(start, right)}
	edit := '{"start":${index},"deleteCount":${deleted},"data":['
	return insert.payload(header + edit, ']}]}')
}
