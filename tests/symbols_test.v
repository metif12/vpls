module main

import modules.server { Silent }
import modules.lsp { DocumentSymbol, SymbolInformation }
import modules.rpc { Payload, RemoteError }
import modules.testkit.protocol { Client }
import modules.text { Position }
import json2

fn test_flat_symbols_use_default_kinds_and_container_names() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"struct Item { field int }\\nenum E { a; b }"}}'
	assert client.notify('textDocument/didOpen', open)! is Silent
	params := '{"textDocument":{"uri":"untitled:x"}}'
	response := client.request('textDocument/documentSymbol', params)!
	payload := response.outcome as Payload
	symbols := payload.decode[[]SymbolInformation]()!
	assert symbols.map(it.name) == ['Item', 'field', 'E', 'a', 'b']
	assert symbols.map(it.kind) == [5, 8, 10, 14, 14]
	assert symbols[0].container_name == none
	assert symbols[1].container_name? == 'Item'
	assert symbols[3].container_name? == 'E'
	for symbol in symbols {
		assert symbol.location.uri == 'untitled:x'
	}
}

fn test_hierarchical_symbols_negotiate_and_convert_selection_ranges() {
	cases := {
		'utf-8':  26
		'utf-16': 22
		'utf-32': 21
	}
	capabilities := '{"general":{"positionEncodings":["\${encoding}"]},' +
		'"textDocument":{"documentSymbol":{' +
		'"hierarchicalDocumentSymbolSupport":true,' +
		'"symbolKind":{"valueSet":[8,23]}}}}'
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"struct Item { /*中😀*/ field int }"}}'
	for encoding, character in cases {
		options := capabilities.replace('\${encoding}', encoding)
		mut client := Client.initialize(options)!
		client.notify('textDocument/didOpen', open)!
		params := '{"textDocument":{"uri":"untitled:x"}}'
		response := client.request('textDocument/documentSymbol', params)!
		payload := response.outcome as Payload
		roots := payload.decode[[]json2.Any]()!
		root := roots[0] as map[string]json2.Any
		assert root['kind']!.int() == 23
		children := root['children']! as []json2.Any
		encoded := json2.encode(children[0])
		field := json2.decode[DocumentSymbol](encoded)!
		assert field.name == 'field'
		assert field.kind == 8
		assert field.selection_range.start == Position{0, character}
		assert field.selection_range.end == Position{0, character + 5}
	}
}

fn test_symbols_follow_edits_and_reject_lost_or_closed_documents() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"fn old() {"}}'
	client.notify('textDocument/didOpen', open)!
	params := '{"textDocument":{"uri":"untitled:x"}}'
	first := client.request('textDocument/documentSymbol', params)!
	before := first.outcome as Payload
	assert before.decode[[]SymbolInformation]()![0].name == 'old'
	broken := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{}]}'
	client.notify('textDocument/didChange', broken)!
	rejected := client.request('textDocument/documentSymbol', params)!
	assert (rejected.outcome as RemoteError).code == -32801
	change := '{"textDocument":{"uri":"untitled:x","version":3},' +
		'"contentChanges":[{"text":"fn fresh() {}"}]}'
	client.notify('textDocument/didChange', change)!
	updated := client.request('textDocument/documentSymbol', params)!
	after := updated.outcome as Payload
	assert after.decode[[]SymbolInformation]()![0].name == 'fresh'
	assert before.decode[[]SymbolInformation]()![0].name == 'old'
	client.notify('textDocument/didClose', params)!
	closed := client.request('textDocument/documentSymbol', params)!
	assert (closed.outcome as RemoteError).code == -32602
}

fn test_symbol_parameters_and_empty_document() {
	mut client := Client.start('utf-8')!
	client.store.open('untitled:x', 1, '')!
	for params in ['[]', '{}', '{"textDocument":{}}'] {
		response := client.request('textDocument/documentSymbol', params)!
		assert (response.outcome as RemoteError).code == -32602
	}
	params := '{"textDocument":{"uri":"untitled:x"}}'
	response := client.request('textDocument/documentSymbol', params)!
	payload := response.outcome as Payload
	assert payload.to_json() == '[]'
}
