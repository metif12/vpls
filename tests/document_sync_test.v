module main

import json2
import modules.rpc { Codec, Id, Notification, Payload, Request, Response }
import modules.server { Action, Session, Silent }
import modules.vfs { Store }

struct Editor {
mut:
	session &Session
}

fn Editor.start(encoding string) !Editor {
	store := Store.new()
	session := Session.new(store)
	mut editor := Editor{ session: session }
	params := '{"capabilities":{"general":' +
		'{"positionEncodings":[${json2.encode(encoding)}]}}}'
	body := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":${params}}'
	response := editor.session.handle(Codec{}.decode(body)!) as Response
	assert response.outcome is Payload
	editor.notify('initialized', '{}')!
	return editor
}

fn (mut e Editor) notify(method string, params string) !Action {
	body := '{"jsonrpc":"2.0","method":${json2.encode(method)},' +
		'"params":${params}}'
	return e.session.handle(Codec{}.decode(body)!)
}

fn test_document_sync_converts_negotiated_coordinates() {
	for encoding, end in {
		'utf-8':  5
		'utf-16': 3
		'utf-32': 2
	} {
		mut editor := Editor.start(encoding)!
		open := '{"textDocument":{"uri":"file:///main.v",' +
			'"languageId":"v","version":1,"text":"a😀b\\r\\n中"}}'
		assert editor.notify('textDocument/didOpen', open)! is Silent
		before := editor.session.document('file:///main.v')!
		change := '{"textDocument":{"uri":"file:///main.v","version":3},' +
			'"contentChanges":[{"range":{"start":{"line":0,"character":1},' +
			'"end":{"line":0,"character":${end}}},"text":"é\\nx"},' +
			'{"range":{"start":{"line":1,"character":1},' +
			'"end":{"line":1,"character":2}},"text":"Z"}]}'
		assert editor.notify('textDocument/didChange', change)! is Silent
		after := editor.session.document('file:///main.v')!
		assert after.text.content == 'aé\nxZ\r\n中'
		assert after.version? == 3
		assert after.id == before.id
		assert before.text.content == 'a😀b\r\n中'
		assert after.revision == before.revision + 1
	}
}

fn test_invalid_batches_and_stale_versions_preserve_document() {
	mut editor := Editor.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":10,"text":"abc"}}'
	editor.notify('textDocument/didOpen', open)!
	before := editor.session.document('untitled:x')!
	stale := '{"textDocument":{"uri":"untitled:x","version":9},' +
		'"contentChanges":[{"text":"stale"}]}'
	assert editor.notify('textDocument/didChange', stale)! is Notification
	assert editor.session.document('untitled:x')! == before
	change := '{"textDocument":{"uri":"untitled:x","version":11},' +
		'"contentChanges":[{"text":"😀"},{"range":' +
		'{"start":{"line":0,"character":1},' +
		'"end":{"line":0,"character":2}},"text":"x"}]}'
	rejected := editor.notify('textDocument/didChange', change)! as Notification
	assert rejected.method == 'window/logMessage'
	if _ := editor.session.document('untitled:x') {
		assert false
	}
	assert before.text.content == 'abc'
	full := '{"textDocument":{"uri":"untitled:x","version":12},' +
		'"contentChanges":[{"text":"recovered"}]}'
	assert editor.notify('textDocument/didChange', full)! is Silent
	assert editor.session.document('untitled:x')!.text.content == 'recovered'
}

fn test_missing_change_text_requires_newer_full_synchronization() {
	mut editor := Editor.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"abc"}}'
	editor.notify('textDocument/didOpen', open)!
	broken := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{}]}'
	assert editor.notify('textDocument/didChange', broken)! is Notification
	if _ := editor.session.document('untitled:x') {
		assert false
	}
	delta := '{"textDocument":{"uri":"untitled:x","version":3},' +
		'"contentChanges":[{"range":{"start":{"line":0,"character":0},' +
		'"end":{"line":0,"character":1}},"text":"x"}]}'
	assert editor.notify('textDocument/didChange', delta)! is Notification
	old := '{"textDocument":{"uri":"untitled:x","version":2},' +
		'"contentChanges":[{"text":"old"}]}'
	assert editor.notify('textDocument/didChange', old)! is Notification
	full := '{"textDocument":{"uri":"untitled:x","version":4},' +
		'"contentChanges":[{"text":"current"}]}'
	assert editor.notify('textDocument/didChange', full)! is Silent
	assert editor.session.document('untitled:x')!.text.content == 'current'
}

fn test_close_reopen_and_shutdown_obey_lifecycle() {
	mut editor := Editor.start('utf-16')!
	open := '{"textDocument":{"uri":"untitled:x","languageId":"v",' +
		'"version":1,"text":"unsaved"}}'
	editor.notify('textDocument/didOpen', open)!
	before := editor.session.document('untitled:x')!
	close := '{"textDocument":{"uri":"untitled:x"}}'
	editor.notify('textDocument/didClose', close)!
	if _ := editor.session.document('untitled:x') {
		assert false
	}
	editor.notify('textDocument/didOpen', open)!
	assert editor.session.document('untitled:x')!.id == before.id
	shutdown := Request{Id(i32(2)), 'shutdown', none}
	editor.session.handle(shutdown)
	assert editor.notify('textDocument/didClose', close)! is Silent
	assert editor.session.document('untitled:x')!.text.content == 'unsaved'
}
