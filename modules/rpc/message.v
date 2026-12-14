module rpc

import json2
import strings

pub type Id = i32 | string

pub enum Code {
	parse_error       = -32700
	invalid_request   = -32600
	method_not_found  = -32601
	invalid_params    = -32602
	internal_error    = -32603
	not_initialized   = -32002
	request_cancelled = -32800
	content_modified  = -32801
	request_failed    = -32803
}

pub struct Fault {
pub:
	kind    Code
	message string
}

pub fn (f Fault) code() int {
	return int(f.kind)
}

pub fn (f Fault) msg() string {
	return f.message
}

type JsonBody = []string | string

pub struct Frame {
pub:
	prefix string
	suffix string
}

pub fn (f Frame) fragments(payload Payload) []string {
	if payload.text is string { return [f.prefix, payload.text, f.suffix] }
	body := payload.text as []string
	mut parts := []string{cap: body.len + 2}
	parts << f.prefix
	parts << body
	parts << f.suffix
	return parts
}

pub struct Payload {
	text JsonBody = 'null'
}

pub fn Payload.fragments(parts ...string) Payload {
	return Payload{parts}
}

pub fn Payload.from[T](value T) Payload {
	$if T is json2.JsonEncoder {
		return Payload{value.to_json()}
	} $else $if T is $array {
		mut output := strings.new_builder(value.len * int(sizeof(value[0])))
		json2.encode_append(value, mut output)
		return Payload{output.str()}
	} $else {
		return Payload{json2.encode(value)}
	}
}

pub fn (p Payload) field(name string) Payload {
	prefix := '{' + json2.encode(name) + ':'
	frame := Frame{prefix, '}'}
	return Payload{frame.fragments(p)}
}

pub fn (p Payload) decode[T]() !T {
	mut tokens := json2.DecodeBuffer{}
	return json2.decode_reuse[T](p.to_json(), mut tokens, strict: true)
}

pub fn (p Payload) to_json() string {
	return match p.text {
		string { p.text }
		[]string { p.text.join('') }
	}
}

pub struct ArrayOutput {
pub mut:
	buffer strings.Builder
mut:
	chunks []string
}

pub fn (a &ArrayOutput) full() bool {
	return a.chunks.len > 0 || a.buffer.len >= output_chunk_bytes
}

pub fn (mut a ArrayOutput) reserve[T](count int) {
	width := int(sizeof(T))
	capacity := int_min(count, output_chunk_bytes / width) * width
	a.buffer.ensure_cap(capacity)
}

pub fn (mut a ArrayOutput) write[T](item T) {
	separator := if a.buffer.len == 0 { `[` } else { `,` }
	a.buffer.write_u8(separator)
	a.encode(item)
}

pub fn (mut a ArrayOutput) encode[T](item T) {
	if a.buffer.len >= output_chunk_bytes {
		a.chunks << a.buffer.str()
	}
	json2.encode_append(item, mut a.buffer)
}

pub fn (mut a ArrayOutput) finish() Payload {
	if a.buffer.len == 0 { return Payload{'[]'} }
	a.buffer.write_u8(`]`)
	tail := a.buffer.str()
	if a.chunks.len == 0 { return Payload{tail} }
	a.chunks << tail
	chunks := a.chunks
	a.chunks = []
	return Payload{chunks}
}

const output_chunk_bytes = 64 * 1024

pub type Message = Notification | Request | Response

interface ValidatedParams {
	validate() !
}

struct CallPacket[T] {
	jsonrpc string = '2.0'
	id      ?Id
	method  string
	params  ?T
}

pub struct Request {
pub:
	id     Id
	method string
	params ?Payload
}

pub fn (r Request) arguments[T]() !T {
	payload := r.params or {
		return Fault{.invalid_params, 'missing ${r.method} parameters'}
	}
	value := payload.decode[T]() or {
		return Fault{.invalid_params, 'invalid ${r.method} parameters'}
	}
	$if T is ValidatedParams {
		value.validate() or { return Fault{.invalid_params, err.msg()} }
	}
	return value
}

pub fn (r Request) encode() string {
	packet := CallPacket[Payload]{
		id:     r.id
		method: r.method
		params: r.params
	}
	return json2.encode(packet)
}

pub struct Notification {
pub:
	method string
	params ?Payload
}

pub fn (n Notification) encode() string {
	return Notification.packet[Payload](n.method, n.params)
}

pub fn Notification.frame(method string, params Frame) Frame {
	header := '{"jsonrpc":"2.0","method":' + json2.encode(method)
	return Frame{header + ',"params":' + params.prefix, params.suffix + '}'}
}

pub fn Notification.packet[T](method string, params ?T) string {
	packet := CallPacket[T]{ method: method, params: params }
	return json2.encode(packet)
}

pub type Outcome = Payload | RemoteError

pub struct RemoteError {
pub:
	code    i32
	message string
	data    ?Payload
}

struct ResponsePacket {
	jsonrpc string = '2.0'
	id      ?Id @[json_null]
	error   ?RemoteError
}

pub struct Response {
pub:
	id      ?Id
	outcome Outcome
}

pub fn Response.failure(id ?Id, fault IError) Response {
	code := match fault {
		Fault { fault.code() }
		else { int(Code.internal_error) }
	}
	remote := RemoteError{
		code:    i32(code)
		message: fault.msg()
	}
	return Response{id, remote}
}

pub fn (r Response) fragments() []string {
	if r.outcome is RemoteError {
		packet := ResponsePacket{ id: r.id, error: r.outcome }
		return [json2.encode(packet)]
	}
	payload := r.outcome as Payload
	id := if value := r.id { json2.encode(value) } else { 'null' }
	header := '{"jsonrpc":"2.0","id":' + id + ',"result":'
	return Frame{header, '}'}.fragments(payload)
}

pub fn (r Response) encode() string {
	return r.fragments().join('')
}
