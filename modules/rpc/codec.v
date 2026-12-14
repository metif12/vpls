module rpc

import strconv

pub struct Codec {
pub:
	max_depth int = 128
}

pub fn (c Codec) decode(text string) !Message {
	fields := c.envelope(text) or {
		return Fault{.parse_error, err.msg()}
	}
	version := fields.jsonrpc.decode_string() or { '' }
	if version != '2.0' {
		return Fault{.invalid_request, 'jsonrpc must be "2.0"'}
	}
	if fields.method != '' {
		return Codec.call(fields)
	}
	return c.response(fields)
}

fn (c Codec) envelope(text string) !Envelope {
	if c.max_depth <= 0 { return error('invalid JSON depth limit') }
	mut d := Document{ Codec: c, text: text }
	d.whitespace()
	d.value(0)!
	d.whitespace()
	if d.position != text.len { return error('trailing JSON data') }
	return d.fields
}

fn Codec.call(fields Envelope) !Message {
	if fields.result != '' || fields.error != '' {
		return Fault{.invalid_request, 'call contains response fields'}
	}
	method := fields.method.decode_string() or {
		return Fault{.invalid_request, 'method must be a string'}
	}
	mut params := ?Payload(none)
	raw := fields.params
	if raw != '' && raw[0] !in [`{`, `[`] {
		return Fault{.invalid_request, 'params must be an object or array'}
	}
	if raw != '' { params = Payload{string(raw)} }
	if fields.id != '' {
		id := Codec.id(fields.id)!
		return Request{id, method, params}
	}
	return Notification{method, params}
}

fn (c Codec) response(fields Envelope) !Message {
	if fields.params != '' || fields.id == '' {
		return Fault{.invalid_request, 'invalid response fields'}
	}
	if (fields.result != '') == (fields.error != '') {
		return Fault{.invalid_request, 'response needs result or error'}
	}
	mut id := ?Id(none)
	if fields.id != 'null' {
		id = Codec.id(fields.id)!
	}
	success := fields.result != ''
	if success && id == none {
		return Fault{.invalid_request, 'successful response needs an id'}
	}
	if success { return Response{id, Payload{string(fields.result)}} }
	data := c.envelope(fields.error) or {
		return Fault{.invalid_request, 'invalid response error'}
	}
	code := Codec.integer(data.code)!
	message := data.message.decode_string() or {
		return Fault{.invalid_request, 'error message must be a string'}
	}
	mut details := ?Payload(none)
	if data.data != '' {
		details = Payload{string(data.data)}
	}
	failure := RemoteError{code, message, details}
	return Response{id, failure}
}

fn Codec.id(text JsonValue) !Id {
	if text.starts_with('"') {
		return Id(text.decode_string()!)
	}
	return Id(Codec.integer(text)!)
}

fn Codec.integer(text string) !i32 {
	number := Integer.parse(text) or {
		return Fault{.invalid_request, 'expected a 32-bit integer'}
	}
	return i32(number)
}

pub type Integer = i32

pub fn Integer.parse(source string) !Integer {
	if !source.is_int() || source[0] == `+` {
		return error('expected a 32-bit integer')
	}
	return Integer(strconv.atoi32(source)!)
}

pub fn Integer.unsigned(source string, field string) !int {
	value := Integer.parse(source)!
	if value < 0 { return error('${field} must be nonnegative') }
	return int(value)
}
