module server

import modules.testkit.protocol
import json2
import modules.analysis { Outline }
import modules.lsp { SymbolInformation }
import modules.project { Module }
import modules.rpc { Codec, Id, Payload, RemoteError, Request, Response }
import modules.lexer { SourceFilter }
import modules.text { Encoding, Edit }
import modules.vfs { FileId, Store }

fn workspace_at(mut session Session, query string) Response {
	packet := '{"jsonrpc":"2.0","id":7,"method":"workspace/symbol",' +
		'"params":{"query":${json2.encode(query)}}}'
	return session.handle(Codec{}.decode(packet) or { panic(err) }) as Response
}

fn test_workspace_symbols_combine_catalog_and_open_documents_without_bodies() {
	mut store := &Store{}
	literal := 'LiteralOnly' + 'A'.repeat(32768)
	rows := "struct Row { cell int }\nfn use() { println('${literal}') }"
	z := store.set_disk('file:///z.v', rows)!
	a := store.set_disk('file:///a.v', 'fn row() { type Hidden = int }')!
	store.open('untitled:outside', 1, 'struct Outside {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	modules := [Module[FileId]{'app', [z, a]}]
	session_workspace.groups = [modules]
	session.documents.projects.structure++
	session.index_workspace([])!
	assert protocol.symbols(mut session, 'LiteralOnly')!.len == 0
	result := workspace_at(mut session, '')
	items := (result.outcome as Payload).decode[[]SymbolInformation]()!
	assert items.map(it.name) == ['row', 'Row', 'cell', 'use', 'Outside']
	uris := [
		'file:///a.v',
		'file:///z.v',
		'file:///z.v',
		'file:///z.v',
		'untitled:outside',
	]
	assert items.map(it.location.uri) == uris
	assert items[2].container_name? == 'Row'
	assert session.documents.projects.cached(FileId(0)) == none
	assert session.documents.files.len() == 1
	selected := workspace_at(mut session, 'ROW')
	matches := (selected.outcome as Payload).decode[[]SymbolInformation]()!
	assert matches.map(it.name) == ['row', 'Row']
	assert session.documents.files.len() == 1
	session_workspace.groups = [[]Module[FileId]{}]
	session.documents.projects.structure++
	session.index_workspace([])!
	assert session.documents.files.len() == 1
	remaining := protocol.symbols(mut session, '')!
	assert remaining.map(it.name) == ['Outside']
}

fn test_workspace_symbols_negotiate_kinds_and_convert_positions() {
	mut store := &Store{}
	content := '/* 中😀 */ struct Row { cell int }'
	id := store.open('untitled:symbols', 1, content)!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	packet := '{"jsonrpc":"2.0","id":0,"method":"initialize",' +
		'"params":{"capabilities":{"workspace":{' +
		'"symbol":{"symbolKind":{"valueSet":[23]}}},' +
		'"textDocument":{"documentSymbol":{"symbolKind":{"valueSet":[8]}}}}}}'
	response := session.handle(Codec{}.decode(packet)!) as Response
	assert response.encode().contains('"workspaceSymbolProvider":true')
	session.state = .running
	document := lsp.DocumentIdentifier{ uri: 'untitled:symbols' }
	params := Payload.from(lsp.DocumentParams{document})
	request := Request{Id(i32(1)), 'textDocument/documentSymbol', params}
	outline := session.handle(request) as Response
	symbols := (outline.outcome as Payload).decode[[]SymbolInformation]()!
	assert symbols.map(it.kind) == [8, 8]
	view := store.view(id)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		session.documents.encoding = encoding
		result := workspace_at(mut session, 'row')
		items := (result.outcome as Payload).decode[[]SymbolInformation]()!
		assert items.len == 1
		assert items[0].kind == 23
		expected := view.text.position(content.index('struct')?, encoding)!
		assert items[0].location.range.start == expected
		assert items[0].location.uri == view.uri
	}
}

fn test_workspace_symbols_invalidate_disk_overlay_and_reject_lost_sources() {
	mut store := &Store{}
	uri := 'file:///changes.v'
	id := store.set_disk(uri, 'struct Disk {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	input := Module[FileId]{'app', [id]}
	session_workspace.groups = [[input]]
	session.documents.projects.structure++
	session.index_workspace([])!
	query := ''
	old := protocol.symbols(mut session, query)!
	assert old[0].name == 'Disk'
	view := store.view(id)!
	before := session.documents.files.parse(view, .declarations)!
	store.open(uri, 1, 'struct Overlay {}')!
	assert protocol.symbols(mut session, query)![0].name == 'Overlay'
	store.change(uri, 2, [Edit{ text: 'struct Edited {}' }], .utf16)!
	assert protocol.symbols(mut session, query)![0].name == 'Edited'
	store.close(uri)!
	assert protocol.symbols(mut session, query)![0].name == 'Disk'
	store.set_disk(uri, 'struct Latest {}')!
	session.refresh_workspace([lsp.FileEvent{uri, .changed}])!
	assert protocol.symbols(mut session, query)![0].name == 'Latest'
	assert old[0].name == 'Disk'
	assert Outline.read(before.syntax.tree)!.items[0].name == 'Disk'
	assert before.text.content == 'struct Disk {}'
	store.open(uri, 3, 'struct Latest {}')!
	session.documents.lost[id] = 3
	lost := workspace_at(mut session, 'no match')
	assert (lost.outcome as RemoteError).code == -32801
	session.documents.lost.clear()
	store.close(uri)!
	session.refresh_workspace([lsp.FileEvent{uri, .deleted}])!
	missing := workspace_at(mut session, '')
	assert (missing.outcome as Payload).to_json() == '[]'
}

fn test_workspace_symbol_index_replaces_only_changed_rows() {
	mut store := &Store{}
	id := store.open('untitled:changes', 1, 'struct Before {}')!
	stable := store.set_disk('file:///stable.v', 'struct Stable {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	session.state = .running
	modules := [Module[FileId]{'app', [id, stable]}]
	session_workspace.groups = [modules]
	session.documents.projects.structure++
	session.index_workspace([])!
	query := ''
	assert protocol.symbols(mut session, query)!.len == 2
	rows := session.documents.files.symbols(store.view(stable)!)!.items
	for version in 2 .. 100 {
		edit := Edit{ text: 'struct Version${version} {}' }
		store.change('untitled:changes', version, [edit], .utf16)!
		items := protocol.symbols(mut session, query)!
		assert items.map(it.name) == ['Stable', 'Version${version}']
		assert session.documents.files.len() == 2
		reused := session.documents.files.symbols(store.view(stable)!)!.items
		assert rows.data == reused.data
	}
}

fn test_workspace_symbols_validate_query_and_lifecycle() {
	store := &Store{}
	mut session := Session.new(store, protocol.Workspace{ store: store })
	early := workspace_at(mut session, '')
	assert (early.outcome as RemoteError).code == -32002
	session.state = .running
	for params in ['{}', '{"query":null}', '{"query":1}', '[]'] {
		packet := '{"jsonrpc":"2.0","id":1,"method":"workspace/symbol",' +
			'"params":${params}}'
		response := session.handle(Codec{}.decode(packet)!) as Response
		assert (response.outcome as RemoteError).code == -32602
	}
	assert (workspace_at(mut session, '').outcome as Payload).to_json() == '[]'
	session.state = .shutdown
	late := workspace_at(mut session, '')
	assert (late.outcome as RemoteError).code == -32600
}

fn test_symbol_index_retires_removed_payloads() {
	mut store := &Store{}
	id := store.open('untitled:churn', 1, 'struct Item {}')!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	view := store.view(id)!
	for _ in 0 .. 100 {
		session.documents.files.symbols(view)!
		assert session.documents.files.len() == 1
		session.documents.files.release(id)
		assert session.documents.files.len() == 0
	}
}

fn test_directory_refresh_only_removes_missing_direct_children() {
	mut catalog := SourceCatalog{}
	uris := ['/app/a.v', '/app/k/c.v', '/app/k/s/d.v', '/app/z.v', '/apps/b.v']
	for uri in uris {
		catalog.update(uri, SourceFilter.new('')!)
	}
	mut changes := map[string]SourceUpdate{}
	catalog.removed('/app', {
		'/app/z.v': true
	}, mut changes)
	assert changes == { '/app/a.v': SourceUpdate.remove }
}
