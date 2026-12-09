module server

import modules.testkit.protocol { DocumentMethod }
import modules.lsp { Location, LocationLink }
import modules.project { Module }
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.text { Encoding, Position }
import modules.vfs { FileId, Store }

const type_definition_request = DocumentMethod{ name: 'typeDefinition', id: i32(7) }

fn test_type_navigation_negotiates_independent_links_and_unicode() {
	mut store := &Store{}
	library := '/* 中😀 */ pub struct Row {}\npub struct Box { pub: row Row }'
	lib := store.set_disk('file:///type-lib.v', library)!
	content := 'import lib\nfn f(box lib.Box) { /* 中😀 */ box.row }'
	app := store.open('untitled:types', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	packet := '{"jsonrpc":"2.0","id":0,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{' +
		'"definition":{"linkSupport":false},' +
		'"typeDefinition":{"linkSupport":true}}}}}'
	response := session.handle(Codec{}.decode(packet)!) as Response
	assert response.encode().contains('"typeDefinitionProvider":true')
	assert !session.navigation.definition.link_support
	assert session.navigation.type_definition.link_support
	session.state = .running
	modules := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session_workspace.groups = [modules]
	session.documents.projects.structure++
	view := store.view(app)!
	target := store.view(lib)!
	declaration := DocumentMethod{ name: 'declaration' }
	field := library.index('row Row')?
	end := field + 'row'.len
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		point := view.text.position(content.last_index('row')?, encoding)!
		result := type_definition_request.at(mut session, view.uri, point)
		links := (result.outcome as Payload).decode[[]LocationLink]()!
		assert links.len == 1
		assert links[0].origin_selection_range.start == point
		assert links[0].target_uri == target.uri
		expected := target.text.position(library.index('Row')?, encoding)!
		assert links[0].target_selection_range.start == expected
		reply := declaration.at(mut session, view.uri, point)
		hits := (reply.outcome as Payload).decode[[]Location]()!
		range := target.text.range(field, end, encoding)!
		assert hits == [Location{target.uri, range}]
	}
	session.navigation = lsp.NavigationCapabilities{}
	point := view.text.position(content.last_index('row')?, .utf32)!
	plain := type_definition_request.at(mut session, view.uri, point)
	locations := (plain.outcome as Payload).decode[[]Location]()!
	assert locations.len == 1
	assert locations[0].uri == target.uri
	store.set_disk(target.uri, library.replace('row Row', 'row int'))!
	changed := type_definition_request.at(mut session, view.uri, point)
	assert (changed.outcome as Payload).to_json() == 'null'
	session.documents.lost[target.id] = 2
	lost := type_definition_request.at(mut session, view.uri, point)
	assert (lost.outcome as RemoteError).code == -32801
}

fn test_type_navigation_validates_lifecycle_and_positions() {
	mut store := &Store{}
	content := '/* 😀 */ struct Row {}\nfn f(row Row) { use(row) }'
	id := store.open('untitled:types', 1, content)!
	view := store.view(id)!
	point := view.text.position(content.last_index('row')?, .utf16)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	early := type_definition_request.at(mut session, view.uri, point)
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	for invalid in [Position{-1, 0}, Position{0, 4}] {
		result := type_definition_request.at(mut session, view.uri, invalid)
		assert (result.outcome as RemoteError).code == -32602
	}
	for params in ['[]', '{}', '{"textDocument":{"uri":"x"}}'] {
		packet := '{"jsonrpc":"2.0","id":1,"method":' +
			'"textDocument/typeDefinition","params":${params}}'
		result := session.handle(Codec{}.decode(packet)!) as Response
		assert (result.outcome as RemoteError).code == -32602
	}
	before := session.documents.project(view)!
	old := before.type_definition(id, content.last_index('row')?)?
	close := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:types"}}}'
	session.handle(Codec{}.decode(close)!)
	closed := type_definition_request.at(mut session, view.uri, point)
	assert (closed.outcome as RemoteError).code == -32602
	reopened := store.open(view.uri, 2, content)!
	assert reopened != id
	after := session.documents.project(store.view(reopened)!)!
	current := after.type_definition(reopened, content.last_index('row')?)?
	assert current.target.symbol != old.target.symbol
	assert before.type_definition(id, content.last_index('row')?)? == old
	session.state = .shutdown
	late := type_definition_request.at(mut session, view.uri, point)
	assert (late.outcome as RemoteError).code == -32600
}
