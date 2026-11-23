module main

import json2
import modules.lsp { PrepareRenameResult, WorkspaceEdit }
import modules.project { Module }
import modules.rpc { Id, Payload, RemoteError, Request, Response }
import modules.testkit.protocol { Client }
import modules.text { EditBuffer, Edit, Encoding }
import modules.vfs { FileId }

fn rename_client(encoding string) !&Client {
	capabilities := '{"general":{"positionEncodings":["${encoding}"]},' +
		'"workspace":{"workspaceEdit":{"documentChanges":true}}}'
	return Client.initialize(capabilities)
}

fn rename_at(mut client Client, method string, point string,
	name string) !Response {
	params := '{"textDocument":{"uri":"untitled:rename"},' +
		'"position":${point},"newName":${json2.encode(name)}}'
	return client.request(method, params)
}

fn test_rename_negotiates_versioned_edits_and_all_position_encodings() {
	encodings := {
		'utf-8':  Encoding.utf8
		'utf-16': .utf16
		'utf-32': .utf32
	}
	for label, encoding in encodings {
		check_rename_encoding(label, encoding)!
	}
}

fn check_rename_encoding(label string, encoding Encoding) ! {
	mut client := rename_client(label)!
	content := 'fn f(value int) { /* 中😀 */ println(value) }'
	id := client.store.open('untitled:rename', 7, content)!
	view := client.store.view(id)!
	offset := content.last_index('value') or { panic('missing use') }
	position := view.text.position(offset, encoding)!
	point := json2.encode(position)
	prepared := rename_at(mut client, 'textDocument/prepareRename', point,
		'')!
	target := (prepared.outcome as Payload).decode[PrepareRenameResult]()!
	assert target.placeholder == 'value'
	assert target.range.start == position
	response := rename_at(mut client, 'textDocument/rename', point, 'item')!
	report := (response.outcome as Payload).decode[WorkspaceEdit]()!
	assert report.document_changes.len == 1
	change := report.document_changes[0]
	assert change.text_document.uri == view.uri
	assert change.text_document.version == 7
	assert change.edits.len == 2
	mut edited := view.text
	for slot := change.edits.len - 1; slot >= 0; slot-- {
		edit := change.edits[slot]
		replacement := Edit{edit.range, edit.new_text}
		mut buffer := EditBuffer(edited).apply([replacement], encoding)!
		edited = buffer.snapshot()
	}
	assert edited.content == content.replace('value', 'item')
	assert client.store.view(id)!.text.content == content
}

fn test_rename_revalidates_edits_close_reopen_and_lost_synchronization() {
	mut client := rename_client('utf-16')!
	content := 'fn f(value int) { println(value) }'
	id := client.store.open('untitled:rename', 1, content)!
	point := '{"line":0,"character":5}'
	prepared := rename_at(mut client, 'textDocument/prepareRename', point,
		'')!
	assert prepared.outcome is Payload
	changed := 'fn f(value int, other int) { println(value) }'
	params := '{"textDocument":{"uri":"untitled:rename","version":2},' +
		'"contentChanges":[{"text":${json2.encode(changed)}}]}'
	client.notify('textDocument/didChange', params)!
	conflict := rename_at(mut client, 'textDocument/rename', point, 'other')!
	assert (conflict.outcome as RemoteError).code == -32803
	accepted := rename_at(mut client, 'textDocument/rename', point, 'item')!
	report := (accepted.outcome as Payload).decode[WorkspaceEdit]()!
	assert report.document_changes[0].text_document.version == 2
	broken := '{"textDocument":{"uri":"untitled:rename","version":3},' +
		'"contentChanges":[{"range":{},"text":"x"}]}'
	client.notify('textDocument/didChange', broken)!
	lost := rename_at(mut client, 'textDocument/rename', point, 'item')!
	assert (lost.outcome as RemoteError).code == -32801
	client.notify('textDocument/didClose',
		'{"textDocument":{"uri":"untitled:rename"}}')!
	closed := rename_at(mut client, 'textDocument/rename', point, 'item')!
	assert (closed.outcome as RemoteError).code == -32602
	current_id := client.store.open('untitled:rename', 8, content)!
	assert current_id != id
	reopened := rename_at(mut client, 'textDocument/rename', point, 'item')!
	latest := (reopened.outcome as Payload).decode[WorkspaceEdit]()!
	assert latest.document_changes[0].text_document.version == 8
	assert client.store.view(current_id)!.text.content == content
	assert report.document_changes[0].text_document.version == 2
}

fn test_rename_validates_capabilities_parameters_and_lifecycle() {
	mut unsupported := Client.initialize('{}')!
	unsupported.store.open('untitled:rename', 1, 'fn f(x int) { x }')!
	point := '{"line":0,"character":5}'
	refused := rename_at(mut unsupported, 'textDocument/rename', point,
		'value')!
	assert (refused.outcome as RemoteError).code == -32803
	mut client := rename_client('utf-16')!
	client.store.open('untitled:rename', 1, 'fn f(x int) { x }')!
	invalid := ['{}', '[]', '{"newName":"value"}']
	for params in invalid {
		result := client.request('textDocument/rename', params)!
		assert (result.outcome as RemoteError).code == -32602
	}
	for name in ['_', 'a b', '@FN', 'type', ''] {
		result := rename_at(mut client, 'textDocument/rename', point, name)!
		assert (result.outcome as RemoteError).code == -32602
	}
	client.session.handle(Request{Id(i32(2)), 'shutdown', none})
	late := rename_at(mut client, 'textDocument/rename', point, 'value')!
	assert (late.outcome as RemoteError).code == -32600
}

fn test_local_rename_isolates_dependencies_and_rejects_closed_disk_sources() {
	mut client := rename_client('utf-16')!
	library := client.store.open('untitled:lib', 1, 'pub struct Row {}')!
	content := 'import lib\nfn f(value lib.Row) { use(value) }'
	app := client.store.open('untitled:rename', 1, content)!
	modules := [
		Module[FileId]{'lib', [library]},
		Module[FileId]{'app', [app]},
	]
	client.modules(modules)
	point := '{"line":1,"character":5}'
	first := rename_at(mut client, 'textDocument/rename', point, 'item')!
	expected := (first.outcome as Payload).decode[WorkspaceEdit]()!
	broken := '{"textDocument":{"uri":"untitled:lib","version":2},' +
		'"contentChanges":[{"range":{},"text":"x"}]}'
	client.notify('textDocument/didChange', broken)!
	local := rename_at(mut client, 'textDocument/rename', point, 'item')!
	assert (local.outcome as Payload).decode[WorkspaceEdit]()! == expected
	application := Module[FileId]{'app', [app]}
	client.modules([application])
	client.store.set_disk('untitled:rename', content)!
	client.notify('textDocument/didClose',
		'{"textDocument":{"uri":"untitled:rename"}}')!
	closed := rename_at(mut client, 'textDocument/rename', point, 'item')!
	assert (closed.outcome as RemoteError).code == -32803
}

fn test_rename_uses_current_open_version_when_disk_and_overlay_share_text() {
	mut client := rename_client('utf-16')!
	uri := 'untitled:rename'
	content := 'fn f(value int) { println(value) }'
	id := client.store.set_disk(uri, content)!
	point := '{"line":0,"character":5}'
	closed := rename_at(mut client, 'textDocument/prepareRename', point, '')!
	assert (closed.outcome as RemoteError).code == -32803
	for version in [7, 11] {
		client.store.open(uri, version, content)!
		assert voidptr(client.store.view(id)!.text) ==
			voidptr(client.store.disk(id)?)
		response := rename_at(mut client, 'textDocument/rename', point, 'item')!
		report := (response.outcome as Payload).decode[WorkspaceEdit]()!
		assert report.document_changes[0].text_document.version == version
		client.store.close(uri)!
		denied := rename_at(mut client, 'textDocument/rename', point, 'item')!
		assert (denied.outcome as RemoteError).code == -32803
	}
}
