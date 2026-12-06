module lsp

import modules.rpc { Payload, Request }

fn test_formatting_requires_lsp_options_and_accepts_extensions() {
	document := '{"textDocument":{"uri":"untitled:test"},"options":'
	valid := '{"tabSize":0,"insertSpaces":true,"editorOption":"value"}'
	raw := Payload.fragments(document, valid, '}')
	request := Request{ method: 'textDocument/formatting', params: raw }
	request.arguments[FormattingParams]()!
	invalid := [
		'null',
		'{}',
		'{"tabSize":2}',
		'{"insertSpaces":true}',
		'{"tabSize":-1,"insertSpaces":false}',
		'{"tabSize":2147483648,"insertSpaces":false}',
		'{"tabSize":1.5,"insertSpaces":false}',
		'{"tabSize":"4","insertSpaces":false}',
		'{"tabSize":2,"insertSpaces":"false"}',
	]
	for options in invalid {
		input := Payload.fragments(document, options, '}')
		probe := Request{ ...request, params: input }
		probe.arguments[FormattingParams]() or { continue }
		assert false, options
	}
}
