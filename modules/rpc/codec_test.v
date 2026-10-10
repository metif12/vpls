module rpc

import json2

fn test_request_ids_preserve_type_and_value() {
	codec := Codec{}
	for id in ['0', '-2147483648', '2147483647', '""', '"0"', '"a\\\"b"'] {
		text := '{"jsonrpc":"2.0","id":${id},"method":"x"}'
		message := codec.decode(text)!
		assert message is Request
		request := message as Request
		encoded := Response.success(request.id, json2.Null{}).encode()
		response := codec.decode(encoded)! as Response
		assert response.id? == request.id
		assert request.params == none
	}
}

fn test_notification_is_only_absence_of_id() {
	message := Codec{}.decode('{"jsonrpc":"2.0","method":"x"}')!
	assert message is Notification
	for id in ['null', 'true', '[]', '{}', '1.5', '1e2', '2147483648'] {
		text := '{"jsonrpc":"2.0","method":"x","id":${id}}'
		Codec{}.assert_rejected(text, .invalid_request)
	}
}

fn test_json_grammar_is_checked_before_envelopes() {
	invalid := [
		'',
		' ',
		'{},',
		'{}{}',
		'[1 2]',
		'[1,]',
		'{"x":1 "y":2}',
		'{"x":}',
		'{"x":1,}',
		'01',
		'-',
		'1.',
		'1e',
		'1e+',
		'"line\nfeed"',
		'"\\x"',
		'"\\u12"',
		'"\\uDC00"',
		'"\\uD800"',
		'"\\uD800\\u0041"',
		'{"jsonrpc":"2.0","jsonrpc":"2.0"}',
		'{"id":1,"\\u0069d":2}',
	]
	for text in invalid {
		Codec{}.assert_rejected(text, .parse_error)
	}
}

fn test_well_formed_json_with_invalid_envelopes() {
	duplicate := '{"jsonrpc":"2.0","id":1,"error":' +
		'{"code":1,"code":2,"message":"x"}}'
	invalid := [
		'null',
		'[]',
		'[{}]',
		'{}',
		'true',
		'1e2',
		'{"jsonrpc":2,"method":"x"}',
		'{"jsonrpc":"1.0","method":"x"}',
		'{"jsonrpc":"2.0","method":1}',
		'{"jsonrpc":"2.0","method":"x","params":null}',
		'{"jsonrpc":"2.0","method":"x","result":null}',
		'{"jsonrpc":"2.0","id":1}',
		'{"jsonrpc":"2.0","id":1,"result":null,"error":{}}',
		'{"jsonrpc":"2.0","id":null,"result":null}',
		'{"jsonrpc":"2.0","id":1,"error":{"code":1}}',
		duplicate,
		'{"jsonrpc":"2.0","id":1,"error":{"code":1.5,"message":"x"}}',
		'{"jsonrpc":"2.0","id":1,"error":{"code":2147483648,"message":"x"}}',
	]
	for text in invalid {
		Codec{}.assert_rejected(text, .invalid_request)
	}
}

fn test_error_data_preserves_absence_null_and_structure() {
	for data in ['', ',"data":null', ',"data":{"a":[1,true,"x"]}'] {
		text := '{"jsonrpc":"2.0","id":null,"error":' +
			'{"code":-32800,"message":"cancelled"${data}}}'
		response := Codec{}.decode(text)! as Response
		failure := response.outcome as RemoteError
		assert (failure.data == none) == (data == '')
		round_trip := Codec{}.decode(response.encode())! as Response
		assert round_trip == response
	}
}

fn test_typed_payload_rejects_quoted_numbers() {
	text := '{"jsonrpc":"2.0","method":"x",' +
		'"params":{"name":"x","items":["1"]}}'
	notification := Codec{}.decode(text)! as Notification
	payload := notification.params?
	if _ := payload.decode[Example]() {
		assert false
	}
}

struct Example {
	name  string
	items []int
}

fn test_unicode_and_lazy_typed_payload() {
	text := '{"jsonrpc":"2.0","id":"\\uD83D\\uDE00",' +
		'"method":"测试","params":{"name":"中文","items":[1,2]}}'
	message := Codec{}.decode(text)! as Request
	assert message.id == Id('😀')
	assert message.method == '测试'
	params := message.params?
	value := params.decode[Example]()!
	assert value.name == '中文'
	assert value.items == [1, 2]
}

fn test_error_response_round_trip_and_null_id() {
	fault := Fault{.invalid_request, 'invalid "request"\n'}
	response := Response.failure(none, fault)
	text := response.encode()
	assert !text.contains('result')
	decoded := Codec{}.decode(text)! as Response
	assert decoded.id == none
	failure := decoded.outcome as RemoteError
	assert failure.code == fault.code()
	assert failure.message == fault.message
}

fn test_depth_limit_and_invalid_utf8() {
	codec := Codec{ max_depth: 2 }
	text := '{"jsonrpc":"2.0","method":"x","params":[]}'
	assert codec.decode(text)! is Notification
	deep := '{"jsonrpc":"2.0","method":"x","params":[[]]}'
	if _ := codec.decode(deep) {
		assert false
	}
	invalid := [u8(0xff)].bytestr()
	if _ := codec.decode(invalid) {
		assert false
	}
}

fn test_unknown_fields_and_scalar_results() {
	results := [
		'null',
		'false',
		'0',
		'""',
		'[]',
		'{}',
		'9007199254740993',
		'-0',
		'1e+300',
		'{"result":null,"error":"value"}',
	]
	for result in results {
		text := '{"jsonrpc":"2.0","id":0,"result":${result},"extra":42}'
		response := Codec{}.decode(text)! as Response
		payload := response.outcome as Payload
		assert payload.text == result
		decoded := Codec{}.decode(response.encode())! as Response
		assert decoded == response
	}
}

fn test_response_preserves_escaped_ids_and_large_payloads() {
	id := Id('中😀\n"\\}')
	values := ['value\n"\\😀'.repeat(10000), '', 'null']
	response := Response.success(id, values)
	decoded := Codec{}.decode(response.encode())! as Response
	assert decoded.id? == id
	payload := decoded.outcome as Payload
	assert payload.decode[[]string]()! == values
}

fn test_encoded_responses_remain_independent_after_buffer_growth() {
	sizes := [0, 1, 2047, 2048, 4096, 65536]
	mut encoded := []string{cap: sizes.len}
	for size in sizes {
		id := Id('"\n😀'.repeat(size))
		response := Response.success(id, 'value'.repeat(size))
		encoded << response.encode()
	}
	gc_collect()
	for slot, size in sizes {
		response := Codec{}.decode(encoded[slot])! as Response
		assert response.id? == Id('"\n😀'.repeat(size))
		payload := response.outcome as Payload
		assert payload.decode[string]()! == 'value'.repeat(size)
	}
}

fn test_failure_maps_internal_errors_and_preserves_protocol_faults() {
	plain := Response.failure(Id(i32(1)), error('failed analysis'))
	internal := plain.outcome as RemoteError
	assert internal.code == int(Code.internal_error)
	assert internal.message == 'failed analysis'
	fault := Fault{.content_modified, 'stale document'}
	response := Response.failure(Id(i32(2)), fault)
	decoded := Codec{}.decode(response.encode())! as Response
	remote := decoded.outcome as RemoteError
	assert remote.code == int(Code.content_modified)
	assert remote.message == 'stale document'
}

fn (c Codec) assert_rejected(text string, expected Code) {
	c.decode(text) or {
		assert err.code() == int(expected), text
		return
	}
	assert false, text
}
