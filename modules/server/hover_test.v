module server

import modules.testkit.protocol { DocumentMethod }
import modules.lsp
import modules.project { Module }
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.text { Encoding, Position }
import modules.vfs { FileId, Store }

const hover_request = DocumentMethod{ name: 'hover', id: '中😀' }

fn test_global_hover_does_not_construct_an_unused_local_world() {
	mut store := &Store{}
	uri := 'untitled:global-hover'
	content := 'struct Item {}\nfn use() { Item{} }'
	id := store.open(uri, 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	view := store.view(id)!
	point := view.text.position(content.last_index('Item')?, .utf16)!
	response := hover_request.at(mut session, uri, point)
	report := (response.outcome as Payload).decode[lsp.Hover]()!
	assert report.contents.value.contains('struct Item')
	assert session.documents.projects.cached(id) != none
}

fn test_hover_protocol_negotiates_markup_and_uses_source_unicode_ranges() {
	mut store := &Store{}
	library := '// 中😀 docs.\npub fn read() int { return 1 }'
	content := 'import lib as api\nfn f() { /* 中😀 */ api.read() }'
	lib := store.set_disk('file:///hover%20lib.v', library)!
	app := store.open('untitled:hover', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	packet := '{"jsonrpc":"2.0","id":0,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{' +
		'"hover":{"contentFormat":["markdown","plaintext"]}}}}}'
	initialized := session.handle(Codec{}.decode(packet)!) as Response
	assert initialized.encode().contains('hoverProvider')
	session.state = .running
	assert session.hover_format == .markdown
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [inputs]
	session.documents.projects.structure++
	session.index_workspace([])!
	view := store.view(app)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		offset := content.index('read()')?
		point := view.text.position(offset, encoding)!
		response := hover_request.at(mut session, view.uri, point)
		report := (response.outcome as Payload).decode[lsp.Hover]()!
		assert report.contents.kind == .markdown
		expected := '```v\npub fn read() int\n```\n\n中😀 docs.'
		assert report.contents.value == expected
		assert report.range.start == point
		assert report.range.end == view.text.position(offset + 4, encoding)!
	}
	session.hover_format = .plaintext
	point := view.text.position(content.index('read()')?, .utf32)!
	response := hover_request.at(mut session, view.uri, point)
	report := (response.outcome as Payload).decode[lsp.Hover]()!
	assert report.contents.value == 'pub fn read() int\n\n中😀 docs.'
	session.documents.lost[lib] = 2
	lost := hover_request.at(mut session, view.uri, point)
	assert (lost.outcome as RemoteError).code == -32801
}

fn test_hover_validates_lifecycle_parameters_and_unknown_positions() {
	mut store := &Store{}
	store.open('untitled:hover', 1, '/* 😀 */ fn f() { missing() }')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	early := hover_request.at(mut session, 'untitled:hover', Position{})
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	for point in [Position{-1, 0}, Position{0, 4}] {
		response := hover_request.at(mut session, 'untitled:hover', point)
		assert (response.outcome as RemoteError).code == -32602
	}
	for point in [Position{}, Position{0, 16}, Position{0, 999}] {
		response := hover_request.at(mut session, 'untitled:hover', point)
		assert response.encode().contains('"result":null')
	}
	packet := '{"jsonrpc":"2.0","id":1,"method":"textDocument/hover"}'
	missing := session.handle(Codec{}.decode(packet)!) as Response
	assert (missing.outcome as RemoteError).code == -32602
	session.state = .shutdown
	late := hover_request.at(mut session, 'untitled:hover', Position{})
	assert (late.outcome as RemoteError).code == -32600
}
