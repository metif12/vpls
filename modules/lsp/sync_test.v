module lsp

import json2 { decode }
import modules.rpc { Codec, Notification, Payload }

struct CollectedText {
mut:
	value string
}

pub fn (mut c CollectedText) from_json_string(value string) ! {
	gc_collect()
	c.value = value
}

struct VersionCollection {
	VersionedParams
	collected CollectedText
}

fn test_embedded_version_survives_collection_during_decode() {
	document := '{"uri":"file:///app/main.v","version":144}'
	source := '{"textDocument":${document},"collected":"alive"}'
	for _ in 0 .. 32 {
		params := decode[VersionCollection](source, strict: true)!
		assert params.text_document.version()! == 144
		assert params.collected.value == 'alive'
	}
}

fn test_decoded_change_keeps_values_independent_of_decoder_storage() {
	point := '{"line":1314,"character":0}'
	range := '{"start":${point},"end":${point}}'
	change := '{"range":${range},"text":"next"}'
	document := '{"uri":"file:///app/main.v","version":144}'
	source := '{"textDocument":${document},"contentChanges":[${change}]}'
	for _ in 0 .. 256 {
		params := decode[DidChangeParams](source, strict: true)!
		gc_collect()
		assert params.text_document.version()! == 144
		input := decode[InputRange](range, strict: true)!
		gc_collect()
		assert input.range()!.start.line == 1314
		edits := params.edits()!
		actual := edits[0].range?
		assert actual.end.character == 0
	}
}

fn test_encoding_negotiation_honors_supported_client_order() {
	empty := '{"general":{"positionEncodings":[]}}'
	mixed := '{"general":{"positionEncodings":["unknown","utf-8","utf-16"]}}'
	utf32 := '{"general":{"positionEncodings":["utf-32","utf-8"]}}'
	utf16 := '{"general":{"positionEncodings":["utf-16","utf-8"]}}'
	cases := {
		'{}':  'utf-16'
		empty: 'utf-16'
		mixed: 'utf-8'
		utf32: 'utf-32'
		utf16: 'utf-16'
	}
	body := '{"jsonrpc":"2.0","method":"test",' +
		'"params":{"capabilities":\${capabilities}}}'
	for capabilities, expected in cases {
		request := body.replace('\${capabilities}', capabilities)
		note := Codec{}.decode(request)! as Notification
		params := note.params?.decode[InitializeParams]()!
		result := params.capabilities.negotiate()
		assert json2.encode(result.position_encoding) == '"${expected}"'
		assert result.text_document_sync.open_close
		assert result.text_document_sync.change == 2
	}
}

fn test_versions_are_strict_integers() {
	body := '{"jsonrpc":"2.0","method":"test","params":' +
		'{"textDocument":{"uri":"untitled:x","version":\${version}},' +
		'"contentChanges":[]}}'
	versions := [
		'1.5',
		'1e2',
		'"2"',
		'2147483648',
		'-2147483649',
		'null',
		'{}',
		'{"parsed":true,"value":1}',
	]
	for version in versions {
		request := body.replace('\${version}', version)
		note := Codec{}.decode(request)! as Notification
		params := note.params?.decode[DidChangeParams]() or { continue }
		params.text_document.version() or { continue }
		assert false, version
	}
}

fn test_positions_require_nonnegative_integer_fields() {
	body := '{"jsonrpc":"2.0","method":"test","params":' +
		'{"textDocument":{"uri":"untitled:x","version":1},' +
		'"contentChanges":[{"range":{"start":\${point},' +
		'"end":{"line":0,"character":0}},"text":""}]}}'
	for line in ['-1', '1.5', '1e2', '"0"', '2147483648', '{}'] {
		point := '{"line":${line},"character":0}'
		request := body.replace('\${point}', point)
		note := Codec{}.decode(request)! as Notification
		params := note.params?.decode[DidChangeParams]()!
		params.edits() or { continue }
		assert false, line
	}
}

fn test_missing_fields_and_null_range_cannot_become_full_edits() {
	changes := [
		'{"range":null,"text":"x"}',
		'{"range":{},"text":"x"}',
		'{"range":{"start":{},"end":{}},"text":"x"}',
		'{"range":{"start":{"line":0},"end":{"line":0}},"text":"x"}',
	]
	body := '{"jsonrpc":"2.0","method":"test","params":' +
		'{"textDocument":{"uri":"untitled:x","version":1},' +
		'"contentChanges":[\${change}]}}'
	for change in changes {
		request := body.replace('\${change}', change)
		note := Codec{}.decode(request)! as Notification
		params := note.params?.decode[DidChangeParams]()!
		params.edits() or { continue }
		assert false, change
	}
}

fn test_full_edit_preserves_empty_text() {
	body := '{"jsonrpc":"2.0","method":"test","params":' +
		'{"textDocument":{"uri":"untitled:x","version":-1},' +
		'"contentChanges":[{"text":""}]}}'
	note := Codec{}.decode(body)! as Notification
	params := note.params?.decode[DidChangeParams]()!
	edits := params.edits()!
	assert params.text_document.version()! == -1
	assert edits.len == 1
	assert edits[0].range == none
	assert edits[0].text == ''
}

fn test_log_notification_is_a_notification_on_the_wire() {
	params := Payload.from(LogMessage{ message: 'invalid change' })
	note := Notification{'window/logMessage', params}
	decoded := Codec{}.decode(note.encode())!
	assert decoded is Notification
}

fn test_file_events_validate_protocol_change_types() {
	invalid := ['0', '4', '-1', '1.5', '2.0', '2e0', '"changed"', 'null']
	for kind in invalid {
		body := '{"changes":[{"uri":"file:///source.v","type":${kind}}]}'
		decode[DidChangeWatchedFilesParams](body, strict: true) or { continue }
		assert false, kind
	}
	body := '{"changes":[{"uri":"file:///source.v","type":2}]}'
	params := decode[DidChangeWatchedFilesParams](body, strict: true)!
	assert params.changes[0].kind == .changed
	assert json2.encode(params) == body
}

fn test_save_capability_requires_client_support() {
	assert !ClientCapabilities{}.negotiate().text_document_sync.save
	for enabled in [false, true] {
		options := '{"synchronization":{"didSave":${enabled}}}'
		body := '{"textDocument":${options}}'
		client := decode[ClientCapabilities](body, strict: true)!
		assert client.negotiate().text_document_sync.save == enabled
	}
}

fn test_will_save_requires_a_standard_integer_reason() {
	document := '{"textDocument":{"uri":"untitled:x"}'
	input := document + ',"reason":'
	invalid := ['null', '0', '4', '-1', '1.5', '2e0', '"manual"', '"2"']
	mut packets := [document + '}']
	for value in invalid { packets << input + value + '}' }
	for body in packets {
		decode[WillSaveParams](body, strict: true) or { continue }
		assert false, body
	}
	reasons := [SaveReason.manual, .after_delay, .focus_out]
	for i, expected in reasons {
		body := input + '${i + 1}}'
		params := decode[WillSaveParams](body, strict: true)!
		assert params.reason == expected
		assert json2.encode(params) == body
	}
}

fn test_save_edits_negotiate_independently_of_code_lens_settings() {
	sync := '"synchronization":{"willSaveWaitUntil":true}'
	caps := '{"textDocument":{${sync}}}'
	for option in ['true', 'false', 'null', '"true"', '{}'] {
		settings := '{"runnableCommand":"run","formatOnSave":${option}}'
		body := '{"capabilities":${caps},"initializationOptions":${settings}}'
		params := decode[InitializeParams](body, strict: true)!
		assert params.lenses().runnables()
		advertised := params.capabilities.negotiate(params.formatting(true))
		assert advertised.text_document_sync.save_edits == (option == 'true')
	}
	options := '"initializationOptions":{"formatOnSave":true}'
	missing := '{"capabilities":{},${options}}'
	for body in [missing, '{"capabilities":${caps}}'] {
		params := decode[InitializeParams](body, strict: true)!
		server := params.capabilities.negotiate(params.formatting(true))
		assert !server.text_document_sync.save_edits
	}
}
