module lsp

import json2

fn test_completion_negotiates_optional_variable_kind_and_provider() {
	cases := {
		'{}':                                        true
		'{"completionItemKind":{}}':                 true
		'{"completionItemKind":{"valueSet":[1,6]}}': true
		'{"completionItemKind":{"valueSet":[]}}':    false
		'{"completionItemKind":{"valueSet":[1]}}':   false
	}
	for encoded, supported in cases {
		capabilities := json2.decode[CompletionCapabilities](encoded)!
		assert (capabilities.options().kind(.variable) != none) == supported
	}
	provider := ClientCapabilities{}.negotiate().completion
	assert provider.resolve_provider
	assert provider.triggers == ['.']
}

fn test_completion_validates_trigger_context() {
	prefix := '{"textDocument":{"uri":"untitled:c"},' +
		'"position":{"line":0,"character":0},"context":'
	valid := [
		'null',
		'{"triggerKind":1}',
		'{"triggerKind":3}',
		'{"triggerKind":2,"triggerCharacter":"."}',
	]
	for context in valid {
		params := json2.decode[CompletionParams](prefix + context + '}')!
		params.validate()!
	}
	invalid := [
		'{"triggerKind":0}',
		'{"triggerKind":4}',
		'{"triggerKind":1.0}',
		'{"triggerKind":"1"}',
		'{"triggerKind":2}',
		'{"triggerKind":2,"triggerCharacter":""}',
		'{"triggerKind":2,"triggerCharacter":"ab"}',
	]
	for context in invalid {
		params := json2.decode[CompletionParams](prefix + context + '}')!
		if _ := params.validate() {
			assert false, context
		}
	}
}
