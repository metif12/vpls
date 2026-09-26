module lsp

import modules.rpc { Codec, Notification, Payload }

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
		assert result.position_encoding == expected
		assert result.text_document_sync.open_close
		assert result.text_document_sync.change == 2
	}
}

fn test_versions_are_strict_integers() {
	body := '{"jsonrpc":"2.0","method":"test","params":' +
		'{"textDocument":{"uri":"untitled:x","version":\${version}},' +
		'"contentChanges":[]}}'
	for version in ['1.5', '1e2', '"2"', '2147483648', 'null', '{}'] {
		request := body.replace('\${version}', version)
		note := Codec{}.decode(request)! as Notification
		params := note.params?.decode[DidChangeParams]()!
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
