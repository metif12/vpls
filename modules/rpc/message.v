module rpc

import json2

pub type Id = i32 | string

pub enum Code {
	parse_error      = -32700
	invalid_request  = -32600
	method_not_found = -32601
	invalid_params   = -32602
	internal_error   = -32603
	not_initialized  = -32002
	content_modified = -32801
	request_failed   = -32803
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

pub struct Payload {
	text string = 'null'
}

pub fn Payload.from[T](value T) Payload {
	return Payload{json2.encode(value)}
}

pub fn (p Payload) decode[T]() !T {
	return json2.decode[T](p.text, strict: true)
}

pub fn (p Payload) to_json() string {
	return p.text
}

pub struct Request {
pub:
	id     Id
	method string
	params ?Payload
}

pub struct Notification {
pub:
	method string
	params ?Payload
}

struct NotificationPacket {
	jsonrpc string = '2.0'
	method  string
	params  ?Payload
}

pub fn (n Notification) encode() string {
	packet := NotificationPacket{
		method: n.method
		params: n.params
	}
	return json2.encode(packet)
}

pub struct Response {
pub:
	id      ?Id
	outcome Outcome
}

pub type Outcome = Payload | RemoteError

pub struct RemoteError {
pub:
	code    i32
	message string
	data    ?Payload
}

pub type Message = Notification | Request | Response

pub fn Response.success[T](id Id, value T) Response {
	return Response{
		id:      id
		outcome: Payload.from(value)
	}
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

struct SuccessPacket {
	jsonrpc string = '2.0'
	id      ?Id @[json_null]
	result  Payload
}

struct FailurePacket {
	jsonrpc string = '2.0'
	id      ?Id @[json_null]
	error   RemoteError
}

pub fn (r Response) encode() string {
	if r.outcome is Payload {
		packet := SuccessPacket{
			id:     r.id
			result: r.outcome
		}
		return json2.encode(packet)
	}
	packet := FailurePacket{
		id:    r.id
		error: r.outcome as RemoteError
	}
	return json2.encode(packet)
}
