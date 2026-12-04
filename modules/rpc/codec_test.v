module rpc

import json2 { decode }

type WideInteger = u64

struct EncodedDocument {
	text string
}

fn (d EncodedDocument) to_json() string {
	return d.text
}

fn test_encoded_payload_preserves_completed_output_without_copying() {
	text := '{"value":[1,"中😀",null]}'.clone()
	encoded := Payload.from(EncodedDocument{text})
	assert encoded.to_json() == text
	assert encoded.to_json().str == text.str
	assert encoded.decode[map[string]json2.Any]()!.len == 1
	plain := Payload.from(text)
	assert plain.decode[string]()! == text
	assert plain.to_json() != text
}

fn test_decoding_bounds_escapes_and_surrogate_pairs() {
	input := r'["line\nnext","tail\\slash","quotes\"","plain"]'
	expected := ['line\nnext', 'tail\\slash', 'quotes"', 'plain']
	assert decode[[]string](input, strict: true)! == expected
	invalid := [r'"\ud800\ue000"', r'"\udbff\uffff"']
	for source in invalid {
		decode[string](source, strict: true) or { continue }
		assert false, source
	}
	assert decode[string](r'"\ud800\udc00"')! == rune(0x10000).str()
	assert decode[string](r'"\udbff\udfff"')! == rune(0x10FFFF).str()
}

fn test_integer_encoding_preserves_signed_unsigned_and_alias_limits() {
	unsigned := [u64(0), u64(max_u32), u64(max_i64), max_u64]
	wide := Payload.from(unsigned)
	expected := '[0,4294967295,9223372036854775807,18446744073709551615]'
	assert wide.to_json() == expected
	assert wide.decode[[]u64]()! == unsigned
	signed := [min_i64, i64(-1), i64(0), max_i64]
	narrow := Payload.from(signed)
	assert narrow.to_json() == '[-9223372036854775808,-1,0,9223372036854775807]'
	assert narrow.decode[[]i64]()! == signed
	alias := Payload.from(WideInteger(max_u64))
	assert alias.to_json() == '18446744073709551615'
	tokens := Payload.from([u32(0), u32(127), u32(65535), max_u32])
	assert tokens.to_json() == '[0,127,65535,4294967295]'
}

fn test_integer_encoding_crosses_the_single_digit_boundary() {
	signed := [i64(-10), -9, -1, 0, 1, 9, 10]
	unsigned := [u32(0), 1, 9, 10]
	aliases := [WideInteger(0), WideInteger(9), WideInteger(10)]
	assert Payload.from(signed).to_json() == '[-10,-9,-1,0,1,9,10]'
	assert Payload.from(unsigned).to_json() == '[0,1,9,10]'
	assert Payload.from(aliases).to_json() == '[0,9,10]'
}

fn test_integer_tokens_reject_non_numeric_and_forged_values() {
	invalid := [
		'1.5',
		'1e2',
		'"1"',
		'null',
		'{}',
		'{"parsed":true,"value":1}',
		'[]',
		'true',
		'2147483648',
		'-2147483649',
	]
	for source in invalid {
		Integer.parse(source) or { continue }
		assert false, source
	}
	valid := {
		'-2147483648': i32(-2147483648)
		'-0':          i32(0)
		'144':         i32(144)
		'2147483647':  i32(2147483647)
	}
	for source, expected in valid {
		value := Integer.parse(source)!
		assert value == Integer(expected)
		encoded := json2.encode(value)
		assert decode[i32](encoded, strict: true)! == expected
	}
}

fn test_request_ids_preserve_type_and_value() {
	codec := Codec{}
	for id in ['0', '-2147483648', '2147483647', '""', '"0"', '"a\\\"b"'] {
		text := '{"jsonrpc":"2.0","id":${id},"method":"x"}'
		message := codec.decode(text)!
		assert message is Request
		request := message as Request
		encoded := Response{request.id, Payload.from(json2.Null{})}.encode()
		response := codec.decode(encoded)! as Response
		assert response.id? == request.id
		assert request.params == none
	}
}

fn test_validated_envelope_strings_preserve_escaped_keys_and_values() {
	plain := '{"jsonrpc":"2.0","id":"中😀","method":"x/y"}'
	escaped := r'{"json\u0072pc":"2.\u0030",' +
		r'"\u0069d":"\u4e2d\ud83d\ude00",' +
		r'"metho\u0064":"x\/y"}'
	codec := Codec{}
	before := codec.decode(plain)!
	assert codec.decode(escaped)! == before
	assert (before as Request).method == 'x/y'
	assert (before as Request).id == Id('中😀')
	other := codec.decode('{"jsonrpc":"2.0","id":"other","method":""}')!
	assert (other as Request).method == ''
	assert codec.decode(plain)! == before
}

fn test_envelope_string_spans_exclude_member_separator_whitespace() {
	fields := [
		r'"json\u0072pc" : "2.0"',
		'"id" : 17',
		r'"metho\u0064" : "x/y"',
		'"params" : [ "a,b:c", "中😀" ]',
	]
	codec := Codec{}
	for gap in ['', ' ', '\t', '\n', '\r\n'] {
		members := fields.join(',${gap}')
		input := '${gap}{${gap}${members}${gap}}${gap}'
		message := codec.decode(input)! as Request
		assert message.id == Id(i32(17))
		assert message.method == 'x/y'
		params := message.params or { panic('missing parameters') }
		assert params.decode[[]string]()! == ['a,b:c', '中😀']
	}
}

fn test_nested_error_members_accept_whitespace_and_preserve_values() {
	input := '{"jsonrpc" : "2.0", "id" : 1,\n' +
		'"error" : { "code" : -32601,\t "message" : "failed",\r\n' +
		'"data" : { "reason" : "a,b:c" } } }'
	response := Codec{}.decode(input)! as Response
	expected := decode[json2.Any](input)!
	assert decode[json2.Any](response.encode())! == expected
}

fn test_envelope_extensions_have_no_field_limit_and_reject_duplicate_names() {
	mut fields := ['"jsonrpc":"2.0"', '"method":"x"']
	for index in 0 .. 128 {
		fields << '"extra${index}":${index}'
	}
	content := fields.join(',')
	codec := Codec{}
	message := codec.decode('{${content}}')! as Notification
	assert message.method == 'x'
	assert message.params == none
	duplicate := r'"extra\u0031":0'
	codec.assert_rejected('{${content},${duplicate}}', .parse_error)
}

fn test_envelope_validates_utf8_across_long_string_boundaries() {
	codec := Codec{}
	for length in 4090 .. 4100 {
		prefix := 'a'.repeat(length)
		valid := Response{Id(i32(1)), Payload.from(prefix + '😀')}
		response := codec.decode(valid.encode())! as Response
		payload := response.outcome as Payload
		assert payload.decode[string]()! == prefix + '😀'
		invalid := '{"jsonrpc":"2.0","method":"x","params":["' +
			prefix + '\xf0\x9f"]}'
		codec.assert_rejected(invalid, .parse_error)
	}
}

fn test_shared_json_scanner_preserves_escapes_at_word_boundaries() {
	forms := {
		r'\n':                 '\n'
		r'\"':                 '"'
		r'\\':                 '\\'
		r'\u0000':             '\x00'
		r'\u4e2d\ud83d\ude00': '中😀'
	}
	for spelling, expected in forms {
		verify_scanned_string(spelling, expected)!
	}
}

fn verify_scanned_string(spelling string, expected string) ! {
	codec := Codec{}
	for offset in 0 .. 32 {
		prefix := 'x'.repeat(offset)
		suffix := 'z'.repeat(31 - offset)
		value := '"${prefix}${spelling}${suffix}"'
		payload := Payload{value}
		decoded := prefix + expected + suffix
		assert payload.decode[string]()! == decoded
		text := '{"jsonrpc":"2.0","method":"x","params":[${value}]}'
		message := codec.decode(text)! as Notification
		params := message.params or { return error('missing test payload') }
		assert params.decode[[]string]()! == [decoded]
	}
}

fn test_shared_json_scanner_keeps_protocol_control_characters_invalid() {
	codec := Codec{}
	for offset in 0 .. 32 {
		prefix := 'x'.repeat(offset)
		text := '{"jsonrpc":"2.0","method":"x","params":["${prefix}\n"]}'
		codec.assert_rejected(text, .parse_error)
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
		assert payload.to_json() == result
		decoded := Codec{}.decode(response.encode())! as Response
		assert decoded == response
	}
}

fn test_response_preserves_escaped_ids_and_large_payloads() {
	id := Id('中😀\n"\\}')
	values := ['value\n"\\😀'.repeat(10000), '', 'null']
	response := Response{id, Payload.from(values)}
	decoded := Codec{}.decode(response.encode())! as Response
	assert decoded.id? == id
	payload := decoded.outcome as Payload
	assert payload.decode[[]string]()! == values
}

fn test_decoded_payloads_survive_later_messages_and_failed_decodes() {
	sizes := [0, 1, 2048, 65536, 7]
	mut payloads := []Payload{}
	mut values := []Example{}
	for size in sizes {
		value := Example{'中\n"\\'.repeat(size), [size]}
		encoded := Response{Id(i32(size)), Payload.from(value)}.encode()
		response := Codec{}.decode(encoded)! as Response
		payload := response.outcome as Payload
		payloads << payload
		values << payload.decode[Example]()!
	}
	invalid := Payload{ text: '{"name":[' }
	if _ := invalid.decode[Example]() {
		assert false
	}
	gc_collect()
	for slot, size in sizes {
		value := payloads[slot].decode[Example]()!
		assert value == values[slot]
		assert value.name == '中\n"\\'.repeat(size)
		assert value.items == [size]
	}
}

fn test_encoded_responses_remain_independent_after_buffer_growth() {
	sizes := [0, 1, 2047, 2048, 4096, 65536]
	mut encoded := []string{cap: sizes.len}
	for size in sizes {
		id := Id('"\n😀'.repeat(size))
		response := Response{id, Payload.from('value'.repeat(size))}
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

fn test_envelope_checks_string_markers_at_each_word_boundary() {
	for offset in 0 .. 17 {
		prefix := 'x'.repeat(offset)
		value := prefix + '\x00\b\t\n\"\\中😀' + prefix
		wire := '{"jsonrpc":"2.0","method":' + json2.encode(value) + '}'
		note := Codec{}.decode(wire)! as Notification
		assert note.method == value
		invalid := '"' + prefix + '\x1f' + ' '.repeat(16) + '"'
		mut document := Document{ text: invalid, max_depth: 1 }
		if _ := document.parse() {
			assert false
		}
	}
}

fn test_array_output_owns_completed_fragments_across_reuse() {
	large := '中'.repeat(26000)
	values := [large, '', large, 'end']
	mut output := ArrayOutput{}
	for item in values { output.write(item) }
	first := output.finish()
	assert output.finish().to_json() == '[]'
	output.write('next')
	assert output.finish().decode[[]string]()! == ['next']
	response := Response{Id(i32(1)), first}
	assert response.fragments().len > 3
	decoded := Codec{}.decode(response.encode())! as Response
	assert (decoded.outcome as Payload).decode[[]string]()! == values
	named := first.field('items')
	assert named.decode[map[string][]string]()!['items'] == values
}
