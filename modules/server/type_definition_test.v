module server

import json2
import modules.lsp { Location, LocationLink }
import modules.project { Membership, Module }
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.text { Encoding, Position }
import modules.vfs { FileId, Store }

fn type_at(mut session Session, uri string, position Position) Response {
	params := '{"textDocument":{"uri":${json2.encode(uri)}},' +
		'"position":${json2.encode(position)}}'
	packet := '{"jsonrpc":"2.0","id":7,' +
		'"method":"textDocument/typeDefinition","params":${params}}'
	return session.handle(Codec{}.decode(packet) or { panic(err) }) as Response
}

fn test_type_navigation_negotiates_independent_links_and_unicode() {
	mut store := Store.new()
	library := '/* 中😀 */ pub struct Row {}\npub struct Box { pub: row Row }'
	lib := store.set_disk('file:///type-lib.v', library)!
	content := 'import lib\nfn f(box lib.Box) { /* 中😀 */ box.row }'
	app := store.open('untitled:types', 1, content)!
	mut session := Session.new(store)
	packet := '{"jsonrpc":"2.0","id":0,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{' +
		'"definition":{"linkSupport":false},' +
		'"typeDefinition":{"linkSupport":true}}}}}'
	response := session.handle(Codec{}.decode(packet)!) as Response
	assert response.encode().contains('"typeDefinitionProvider":true')
	assert !session.definition_links
	assert session.type_definition_links
	session.state = .running
	modules := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session.set_modules(Membership.new(modules)!)
	view := store.view(app)!
	target := store.view(lib)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		point := view.text.position(content.last_index('row')?, encoding)!
		result := type_at(mut session, view.uri, point)
		links := (result.outcome as Payload).decode[[]LocationLink]()!
		assert links.len == 1
		assert links[0].origin_selection_range.start == point
		assert links[0].target_uri == target.uri
		expected := target.text.position(library.index('Row')?, encoding)!
		assert links[0].target_selection_range.start == expected
	}
	session.type_definition_links = false
	point := view.text.position(content.last_index('row')?, .utf32)!
	plain := type_at(mut session, view.uri, point)
	locations := (plain.outcome as Payload).decode[[]Location]()!
	assert locations.len == 1
	assert locations[0].uri == target.uri
	store.set_disk(target.uri, library.replace('row Row', 'row int'))!
	changed := type_at(mut session, view.uri, point)
	assert (changed.outcome as Payload).to_json() == 'null'
	session.documents.lost[target.uri] = 2
	lost := type_at(mut session, view.uri, point)
	assert (lost.outcome as RemoteError).code == -32801
}

fn test_type_navigation_validates_lifecycle_and_positions() {
	mut store := Store.new()
	content := '/* 😀 */ struct Row {}\nfn f(row Row) { use(row) }'
	id := store.open('untitled:types', 1, content)!
	view := store.view(id)!
	point := view.text.position(content.last_index('row')?, .utf16)!
	mut session := Session.new(store)
	early := type_at(mut session, view.uri, point)
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	for invalid in [Position{-1, 0}, Position{0, 4}] {
		result := type_at(mut session, view.uri, invalid)
		assert (result.outcome as RemoteError).code == -32602
	}
	for params in ['[]', '{}', '{"textDocument":{"uri":"x"}}'] {
		packet := '{"jsonrpc":"2.0","id":1,' +
			'"method":"textDocument/typeDefinition","params":${params}}'
		result := session.handle(Codec{}.decode(packet)!) as Response
		assert (result.outcome as RemoteError).code == -32602
	}
	before := session.documents.project(view)!
	old := before.type_definition(id, content.last_index('row')?)?
	close := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:types"}}}'
	session.handle(Codec{}.decode(close)!)
	closed := type_at(mut session, view.uri, point)
	assert (closed.outcome as RemoteError).code == -32602
	store.open(view.uri, 2, content)!
	after := session.documents.project(store.view(id)!)!
	current := after.type_definition(id, content.last_index('row')?)?
	assert current.target.symbol != old.target.symbol
	assert before.type_definition(id, content.last_index('row')?)? == old
	session.state = .shutdown
	late := type_at(mut session, view.uri, point)
	assert (late.outcome as RemoteError).code == -32600
}
