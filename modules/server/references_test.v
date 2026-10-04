module server

import json2
import modules.lsp
import modules.project { Membership, Module }
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.text { Encoding, Position }
import modules.vfs { FileId, Store }

fn name_request(mut s Session, method string, uri string,
	position Position, context string) Response {
	params := '{"textDocument":{"uri":${json2.encode(uri)}},' +
		'"position":${json2.encode(position)}${context}}'
	packet := '{"jsonrpc":"2.0","id":1,"method":' +
		'"textDocument/${method}","params":${params}}'
	return s.handle(Codec{}.decode(packet) or { panic(err) }) as Response
}

fn test_reference_and_highlight_protocol_uses_snapshot_unicode_coordinates() {
	mut store := Store.new()
	library := '/* 中😀 */ pub struct Item {}'
	content := '/* 中😀 */ import lib as api\n' +
		'fn f(x api.Item) api.Item { return x }'
	lib := store.set_disk('file:///ref%20lib.v', library)!
	app := store.open('untitled:ref', 1, content)!
	mut session := Session.new(store)
	session.state = .running
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session.set_modules(Membership.new(inputs)!)
	view := store.view(app)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		point := view.text.position(content.index('Item')?, encoding)!
		context := ',"context":{"includeDeclaration":true}'
		response := name_request(mut session, 'references', view.uri,
			point, context)
		locations := (response.outcome as Payload).decode[[]lsp.Location]()!
		assert locations.len == 3
		assert locations[0].uri == 'file:///ref%20lib.v'
		decl := store.view(lib)!.text
		declaration := decl.position(library.index('Item')?, encoding)!
		assert locations[0].range.start == declaration
		assert locations[1].uri == view.uri
		assert locations[1].range.start == point
		highlight := name_request(mut session, 'documentHighlight',
			view.uri, point, '')
		payload := highlight.outcome as Payload
		items := payload.decode[[]lsp.DocumentHighlight]()!
		assert items.len == 2
		assert items[0].range == locations[1].range
		assert items[1].range == locations[2].range
		assert items.all(it.kind == 1)
	}
	point := view.text.position(content.index('Item')?, .utf32)!
	context := ',"context":{"includeDeclaration":false}'
	response := name_request(mut session, 'references', view.uri,
		point, context)
	assert (response.outcome as Payload).decode[[]lsp.Location]()!.len == 2
}

fn test_reference_requests_validate_context_positions_and_lifecycle() {
	mut store := Store.new()
	store.open('untitled:ref', 1, '/* 😀 */ fn f() { f() }')!
	mut session := Session.new(store)
	context := ',"context":{"includeDeclaration":true}'
	early := name_request(mut session, 'references', 'untitled:ref',
		Position{}, context)
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	invalid_contexts := [
		'',
		',"context":{}',
		',"context":{"includeDeclaration":1}',
	]
	for invalid in invalid_contexts {
		response := name_request(mut session, 'references', 'untitled:ref',
			Position{}, invalid)
		assert (response.outcome as RemoteError).code == -32602
	}
	for point in [Position{-1, 0}, Position{0, 4}] {
		response := name_request(mut session, 'references', 'untitled:ref',
			point, context)
		assert (response.outcome as RemoteError).code == -32602
	}
	empty := name_request(mut session, 'references', 'untitled:ref',
		Position{0, 0}, context)
	assert (empty.outcome as Payload).decode[[]lsp.Location]()!.len == 0
	session.state = .shutdown
	late := name_request(mut session, 'documentHighlight', 'untitled:ref',
		Position{}, '')
	assert (late.outcome as RemoteError).code == -32600
}

fn test_references_reject_lost_dependency_synchronization_in_cached_project() {
	mut store := Store.new()
	lib := store.open('untitled:lib', 1, 'pub struct Item {}')!
	app := store.open('untitled:app', 1, 'import lib\nfn f(x lib.Item) {}')!
	mut session := Session.new(store)
	session.state = .running
	inputs := [Module[FileId]{'lib', [lib]}, Module[FileId]{'app', [app]}]
	session.set_modules(Membership.new(inputs)!)
	context := ',"context":{"includeDeclaration":true}'
	point := Position{1, 11}
	before := name_request(mut session, 'references', 'untitled:app',
		point, context)
	assert (before.outcome as Payload).decode[[]lsp.Location]()!.len == 2
	session.documents.lost['untitled:lib'] = 2
	after := name_request(mut session, 'references', 'untitled:app',
		point, context)
	assert (after.outcome as RemoteError).code == -32801
	highlights := name_request(mut session, 'documentHighlight',
		'untitled:app', point, '')
	assert (highlights.outcome as RemoteError).code == -32801
}
