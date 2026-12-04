module main

import modules.server { Silent }
import modules.rpc { Code, Id, Notification, Payload, RemoteError, Request }
import modules.testkit.protocol { Client }

fn test_document_sync_converts_negotiated_coordinates() {
	ends := {
		'utf-8':  5
		'utf-16': 3
		'utf-32': 2
	}
	open := '{"textDocument":{"uri":"file:///main.v",' +
		'"languageId":"v","version":1,"text":"a😀b\\r\\n中"}}'
	change := '{"textDocument":{"uri":"file:///main.v","version":3},' +
		'"contentChanges":[{"range":{"start":{"line":0,"character":1},' +
		'"end":{"line":0,"character":\${end}}},"text":"é\\nx"},' +
		'{"range":{"start":{"line":1,"character":1},' +
		'"end":{"line":1,"character":2}},"text":"Z"}]}'
	for encoding, end in ends {
		mut client := Client.start(encoding)!
		assert client.notify('textDocument/didOpen', open)! is Silent
		id := client.store.id('file:///main.v')?
		before := client.store.view(id)!
		params := change.replace('\${end}', end.str())
		assert client.notify('textDocument/didChange', params)! is Silent
		after := client.store.view(id)!
		assert after.text.content == 'aé\nxZ\r\n中'
		assert after.version? == 3
		assert after.id == before.id
		assert before.text.content == 'a😀b\r\n中'
		assert after.revision == before.revision + 1
	}
}

fn test_invalid_batches_and_stale_versions_preserve_document() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":10,"text":"abc"}}'
	client.notify('textDocument/didOpen', open)!
	id := client.store.id('untitled:x')?
	before := client.store.view(id)!
	stale := '{"textDocument":{"uri":"untitled:x","version":9},' +
		'"contentChanges":[{"text":"stale"}]}'
	assert client.notify('textDocument/didChange', stale)! is Notification
	assert client.store.view(id)! == before
	duplicate := '{"textDocument":{"uri":"untitled:x","version":10},' +
		'"contentChanges":[{}]}'
	assert client.notify('textDocument/didChange', duplicate)! is Notification
	params := '{"textDocument":{"uri":"untitled:x"}}'
	current := client.request('textDocument/diagnostic', params)!
	assert current.outcome is Payload
	change := '{"textDocument":{"uri":"untitled:x","version":11},' +
		'"contentChanges":[{"text":"😀"},{"range":' +
		'{"start":{"line":0,"character":1},' +
		'"end":{"line":0,"character":2}},"text":"x"}]}'
	rejected := client.notify('textDocument/didChange', change)! as Notification
	assert rejected.method == 'window/logMessage'
	response := client.request('textDocument/diagnostic', params)!
	failure := response.outcome as RemoteError
	assert failure.code == int(Code.content_modified)
	assert client.store.view(id)! == before
	assert before.text.content == 'abc'
	full := '{"textDocument":{"uri":"untitled:x","version":12},' +
		'"contentChanges":[{"text":"recovered"}]}'
	assert client.notify('textDocument/didChange', full)! is Silent
	assert client.store.view(id)!.text.content == 'recovered'
}

fn test_missing_change_text_requires_newer_full_synchronization() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"abc"}}'
	client.notify('textDocument/didOpen', open)!
	id := client.store.id('untitled:x')?
	broken := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{}]}'
	assert client.notify('textDocument/didChange', broken)! is Notification
	params := '{"textDocument":{"uri":"untitled:x"}}'
	response := client.request('textDocument/diagnostic', params)!
	failure := response.outcome as RemoteError
	assert failure.code == int(Code.content_modified)
	delta := '{"textDocument":{"uri":"untitled:x","version":3},' +
		'"contentChanges":[{"range":{"start":{"line":0,"character":0},' +
		'"end":{"line":0,"character":1}},"text":"x"}]}'
	assert client.notify('textDocument/didChange', delta)! is Notification
	old := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"text":"old"}]}'
	assert client.notify('textDocument/didChange', old)! is Notification
	full := '{"textDocument":{"uri":"untitled:x","version":4},' +
		'"contentChanges":[{"text":"current"}]}'
	assert client.notify('textDocument/didChange', full)! is Silent
	assert client.store.view(id)!.text.content == 'current'
}

fn test_close_reopen_and_shutdown_obey_lifecycle() {
	mut client := Client.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"unsaved"}}'
	client.notify('textDocument/didOpen', open)!
	id := client.store.id('untitled:x')?
	close := '{"textDocument":{"uri":"untitled:x"}}'
	client.notify('textDocument/didClose', close)!
	if _ := client.store.view(id) {
		assert false
	}
	client.notify('textDocument/didOpen', open)!
	reopened := client.store.id('untitled:x')?
	assert reopened != id
	shutdown := Request{Id(i32(2)), 'shutdown', none}
	client.session.handle(shutdown)
	assert client.notify('textDocument/didClose', close)! is Silent
	assert client.store.view(reopened)!.text.content == 'unsaved'
}
