module rpc

import json2
import strconv

pub struct Codec {
pub:
	max_depth int = 128
}

pub fn (c Codec) decode(text string) !Message {
	mut document := Document{
		text:      text
		max_depth: c.max_depth
	}
	fields := document.parse() or {
		return Fault{.parse_error, err.msg()}
	}
	version := json2.decode[string](fields['jsonrpc'], strict: true) or {
		return Fault{.invalid_request, 'jsonrpc must be "2.0"'}
	}
	if version != '2.0' {
		return Fault{.invalid_request, 'jsonrpc must be "2.0"'}
	}
	if 'method' in fields {
		return Codec.call(fields)
	}
	return c.response(fields)
}

fn Codec.call(fields map[string]string) !Message {
	if 'result' in fields || 'error' in fields {
		return Fault{.invalid_request, 'call contains response fields'}
	}
	method := json2.decode[string](fields['method'], strict: true) or {
		return Fault{.invalid_request, 'method must be a string'}
	}
	mut params := ?Payload(none)
	if raw := fields['params'] {
		if raw[0] !in [`{`, `[`] {
			return Fault{.invalid_request, 'params must be an object or array'}
		}
		params = Payload{raw}
	}
	if raw := fields['id'] {
		id := Codec.id(raw)!
		return Request{id, method, params}
	}
	return Notification{method, params}
}

fn (c Codec) response(fields map[string]string) !Message {
	if 'params' in fields || 'id' !in fields {
		return Fault{.invalid_request, 'invalid response fields'}
	}
	if ('result' in fields) == ('error' in fields) {
		return Fault{.invalid_request, 'response needs result or error'}
	}
	mut id := ?Id(none)
	if fields['id'] != 'null' {
		id = Codec.id(fields['id'])!
	}
	if result := fields['result'] {
		if id == none {
			return Fault{.invalid_request, 'successful response needs an id'}
		}
		return Response{id, Payload{result}}
	}
	mut document := Document{
		text:      fields['error']
		max_depth: c.max_depth
	}
	data := document.parse() or {
		return Fault{.invalid_request, 'invalid response error'}
	}
	code := Codec.integer(data['code'])!
	message := json2.decode[string](data['message'], strict: true) or {
		return Fault{.invalid_request, 'error message must be a string'}
	}
	details := if raw := data['data'] { ?Payload(Payload{raw}) } else { none }
	failure := RemoteError{code, message, details}
	return Response{id, failure}
}

fn Codec.id(text string) !Id {
	if text.starts_with('"') {
		return Id(json2.decode[string](text, strict: true)!)
	}
	return Id(Codec.integer(text)!)
}

fn Codec.integer(text string) !i32 {
	if text.len == 0 || text.contains_any('.eE') {
		return Fault{.invalid_request, 'expected a 32-bit integer'}
	}
	number := strconv.common_parse_int(text, 10, 32, true, true) or {
		return Fault{.invalid_request, 'expected a 32-bit integer'}
	}
	return i32(number)
}
