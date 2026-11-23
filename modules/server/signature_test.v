module server

import modules.testkit.protocol { DocumentMethod }
import modules.lsp
import modules.project { Module }
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.text { Edit, Encoding, Position }
import modules.vfs { FileId, Store }

const signature_request = DocumentMethod{
	name:    'signatureHelp'
	id:      '中😀'
	context: '{"triggerKind":2,"triggerCharacter":",","isRetrigger":true}'
}

fn test_signature_without_call_syntax_does_not_construct_a_project() {
	mut store := &Store{}
	uri := 'untitled:no-call'
	content := 'import lib\nfn work(value lib.Item) {}'
	id := store.open(uri, 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	view := store.view(id)!
	point := view.text.position(content.index('work')?, .utf16)!
	response := signature_request.at(mut session, uri, point)
	assert (response.outcome as Payload).to_json() == 'null'
	assert session.documents.projects.cached(id) == none
}

fn test_signature_positions_and_dependency_snapshots() {
	mut store := &Store{}
	library := '// Old.\npub fn read(a int, b string) {}'
	lib := store.set_disk('file:///signature-lib.v', library)!
	content := 'import lib as api\nfn f() { /* 中😀 */ api.read(1, "x") }'
	app := store.open('untitled:signature', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	packet := '{"jsonrpc":"2.0","id":0,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{"signatureHelp":{' +
		'"signatureInformation":{"documentationFormat":["markdown"],' +
		'"parameterInformation":{"labelOffsetSupport":true}}}}}}}'
	response := session.handle(Codec{}.decode(packet)!) as Response
	assert response.encode().contains('signatureHelpProvider')
	session.state = .running
	modules := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [modules]
	session.documents.projects.structure++
	session.index_workspace([])!
	view := store.view(app)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		position := view.text.position(content.index('"x"')?, encoding)!
		result := signature_request.at(mut session, view.uri, position)
		payload := result.outcome as Payload
		help := payload.decode[lsp.SignatureHelp]()!
		assert help.active_parameter? == 1
		assert help.signatures[0].label == 'pub fn read(a int, b string)'
		assert help.signatures[0].documentation?.value == 'Old.'
		assert help.signatures[0].documentation?.kind == .markdown
	}
	store.set_disk('file:///signature-lib.v',
		'// New.\npub fn read(a int, rest ...string) {}')!
	point := view.text.position(content.index('"x"')?, .utf32)!
	updated := signature_request.at(mut session, view.uri, point)
	payload := updated.outcome as Payload
	help := payload.decode[lsp.SignatureHelp]()!
	assert help.signatures[0].label == 'pub fn read(a int, rest ...string)'
	assert help.signatures[0].documentation?.value == 'New.'
	session.documents.lost[lib] = 2
	lost := signature_request.at(mut session, view.uri, point)
	assert (lost.outcome as RemoteError).code == -32801
}

fn test_signature_protocol_rejects_bad_input_and_refreshes_after_edits() {
	mut store := &Store{}
	content := '/* 😀 */ fn target(a int, b int) {}\nfn f() { target(1, 2) }'
	id := store.open('untitled:signature-edits', 1, content)!
	view := store.view(id)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	point := view.text.position(content.index('2)')?, .utf16)!
	early := signature_request.at(mut session, view.uri, point)
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	for invalid in [Position{-1, 0}, Position{0, 4}] {
		response := signature_request.at(mut session, view.uri, invalid)
		assert (response.outcome as RemoteError).code == -32602
	}
	initial := signature_request.at(mut session, view.uri, point)
	assert (initial.outcome as Payload).decode[lsp.SignatureHelp]()!
		.active_parameter? == 1
	changed := content.replace('target(1, 2)', 'target(')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	end := current.text.position(changed.index('target( }')? + 7, .utf16)!
	result := signature_request.at(mut session, view.uri, end)
	assert (result.outcome as Payload).decode[lsp.SignatureHelp]()!
		.active_parameter? == 0
	for params in ['[]', '{}', '{"textDocument":{"uri":"x"}}'] {
		packet := '{"jsonrpc":"2.0","id":1,' +
			'"method":"textDocument/signatureHelp","params":${params}}'
		response := session.handle(Codec{}.decode(packet)!) as Response
		assert (response.outcome as RemoteError).code == -32602
	}
	unknown := signature_request.at(mut session, view.uri, Position{})
	assert unknown.encode().contains('"result":null')
	session.state = .shutdown
	late := signature_request.at(mut session, view.uri, point)
	assert (late.outcome as RemoteError).code == -32600
}
