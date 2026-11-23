module main

import modules.testkit.semantic
import modules.testkit.io { Memory }
import modules.project { BuildConfig, Discovery }
import modules.server { Silent }
import modules.rpc { Payload, RemoteError }
import modules.testkit.protocol { Client, SelectionModel }
import modules.text { Encoding, Snapshot }
import json2

fn test_selection_requests_preserve_order_in_all_position_encodings() {
	source := 'fn f(){/*中😀*/ foo(1+2)}\r\n'
	snapshot := Snapshot.new(source)!
	file := semantic.file(.file, snapshot)!
	model := SelectionModel{file.syntax.tree}
	offsets := [source.index('foo')?, 0, source.len, source.index('2')?, 0]
	for name, encoding in {
		'utf-8':  Encoding.utf8
		'utf-16': .utf16
		'utf-32': .utf32
	} {
		mut client := Client.start(name)!
		open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
			'"version":1,"text":${json2.encode(source)}}}'
		assert client.notify('textDocument/didOpen', open)! is Silent
		positions := offsets.map(snapshot.position(it, encoding)!)
		params := '{"textDocument":{"uri":"untitled:x"},' +
			'"positions":${json2.encode(positions)}}'
		response := client.request('textDocument/selectionRange', params)!
		model.report(offsets, response.outcome as Payload, encoding)!
		clamped := '{"textDocument":{"uri":"untitled:x"},' +
			'"positions":[{"line":99,"character":99}]}'
		end := client.request('textDocument/selectionRange', clamped)!
		model.report([source.len], end.outcome as Payload, encoding)!
	}
}

fn test_selection_lifecycle_recovers_after_full_sync_and_disk_fallback() {
	mut client := Client.start('utf-16')!
	mut memory := &Memory{
		directories: {
			'/': []string{}
		}
		contents:    {
			'/selection.v': 'fn disk() {}'
		}
	}
	config := BuildConfig.from_platform('linux', 'amd64')!
	search := []string{}
	mut workspace := client.workspace?
	workspace.loader = Discovery{ fs: memory, config: config, roots: search }
	uri := 'file:///selection.v'
	client.store.set_disk(uri, 'fn disk() {}')!
	params := '{"textDocument":{"uri":"${uri}"},"positions":' +
		'[{"line":0,"character":3}]}'
	open := '{"textDocument":{"uri":"${uri}","languageId":"v",' +
		'"version":1,"text":"fn old("}}'
	client.notify('textDocument/didOpen', open)!
	first := client.request('textDocument/selectionRange', params)!
	assert first.outcome is Payload
	invalid := '{"textDocument":{"uri":"${uri}","version":2},' +
		'"contentChanges":[{}]}'
	client.notify('textDocument/didChange', invalid)!
	lost := client.request('textDocument/selectionRange', params)!
	assert (lost.outcome as RemoteError).code == -32801
	change := '{"textDocument":{"uri":"${uri}","version":3},' +
		'"contentChanges":[{"text":"fn fresh() {}"}]}'
	client.notify('textDocument/didChange', change)!
	fresh := client.request('textDocument/selectionRange', params)!
	assert fresh.outcome is Payload
	previous := (first.outcome as Payload).to_json()
	assert (fresh.outcome as Payload).to_json() != previous
	client.notify('textDocument/didClose', '{"textDocument":{"uri":"${uri}"}}')!
	fallback := client.request('textDocument/selectionRange', params)!
	file := semantic.file(.file, Snapshot.new('fn disk() {}')!)!
	model := SelectionModel{file.syntax.tree}
	model.report([3], fallback.outcome as Payload, .utf16)!
}

fn test_selection_rejects_invalid_input_and_unknown_documents() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"/*😀*/"}}'
	client.notify('textDocument/didOpen', open)!
	invalid := [
		'{}',
		'{"textDocument":{"uri":"untitled:x"}}',
		'{"textDocument":{"uri":"untitled:missing"},"positions":[]}',
		'{"textDocument":{"uri":"untitled:x"},"positions":[{}]}',
	]
	for params in invalid {
		response := client.request('textDocument/selectionRange', params)!
		assert (response.outcome as RemoteError).code == -32602
	}
	split := '{"textDocument":{"uri":"untitled:x"},' +
		'"positions":[{"line":0,"character":3}]}'
	response := client.request('textDocument/selectionRange', split)!
	assert (response.outcome as RemoteError).code == -32602
	empty := '{"textDocument":{"uri":"untitled:x"},"positions":[]}'
	zero := client.request('textDocument/selectionRange', empty)!
	assert (zero.outcome as Payload).to_json() == '[]'
}
