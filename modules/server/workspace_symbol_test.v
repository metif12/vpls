module server

import modules.testkit.protocol
import json2
import modules.analysis { Outline }
import modules.lsp { SymbolInformation, WorkspaceSymbol }
import modules.project { Module }
import modules.rpc { Codec, Id, Payload, RemoteError, Request, Response }
import modules.text { Edit, Encoding, Position, Range }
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
	init := (response.outcome as Payload).decode[lsp.InitializeResult]()!
	assert !init.capabilities.workspace_symbols.resolve_provider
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
	session.documents.refresh_workspace([lsp.FileEvent{uri, .changed}])!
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
	session_workspace.groups = []
	session.documents.refresh_workspace([lsp.FileEvent{uri, .deleted}])!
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
	query := ''
	assert protocol.symbols(mut session, query)!.len == 2
	mut files := session.documents.files
	rows := files.symbols(store.view(stable)!, .full)!.items
	for version in 2 .. 100 {
		edit := Edit{ text: 'struct Version${version} {}' }
		store.change('untitled:changes', version, [edit], .utf16)!
		items := protocol.symbols(mut session, query)!
		assert items.map(it.name) == ['Stable', 'Version${version}']
		assert session.documents.files.len() == 2
		reused := files.symbols(store.view(stable)!, .full)!.items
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
		session.documents.files.symbols(view, .full)!
		assert session.documents.files.len() == 1
		session.documents.files.release(id)
		assert session.documents.files.len() == 0
	}
}

fn test_deferred_workspace_symbols_resolve_the_exact_cached_or_open_row() {
	support := '"resolveSupport":{"properties":["location.range"]}'
	caps := '{"workspace":{"symbol":{${support}}}}'
	mut client := protocol.Client.initialize(caps)!
	mut store := client.store
	uri := 'file:///rows.v'
	source := 'struct A { key int }\n/* 😀 */ struct B { key int }'
	id := store.set_disk(uri, source)!
	client.modules([Module[FileId]{'app', [id]}])
	query := '{"query":"key"}'
	method := 'workspaceSymbol/resolve'
	search := 'workspace/symbol'
	items := client.result[[]WorkspaceSymbol[Range]](search, query)!
	assert items.map(it.container_name or { '' }) == ['A', 'B']
	assert items.all(it.location.range == none && it.location.uri == uri)
	assert items[0].data? != items[1].data?
	second := items[1]
	params := json2.encode(second)
	bounds := Range{Position{1, 20}, Position{1, 28}}
	wrong := WorkspaceSymbol[Range]{ ...second, data: items[0].data }
	fault := client.request(method, json2.encode(wrong))!
	assert (fault.outcome as RemoteError).code == -32602
	for budget in [u32(0), 1024] {
		client.session.documents.symbols.budget = budget
		client.session.documents.symbols.remove(uri)
		closed := client.result[WorkspaceSymbol[Range]](method, params)!
		assert closed.location.range? == bounds
		assert closed.SymbolLabel == second.SymbolLabel
		assert closed.data == second.data
	}
	client.open(uri, 1, source)!
	opened := client.result[WorkspaceSymbol[Range]](method, params)!
	assert opened.location.range? == bounds
	repeat := json2.encode(opened)
	assert client.result[WorkspaceSymbol[Range]](method, repeat)! == opened
	mutated := WorkspaceSymbol[Range]{ ...second, tags: [1] }
	annotated := json2.encode(mutated)
	tagged := client.result[WorkspaceSymbol[Range]](method, annotated)!
	assert tagged.tags? == [1]
	store.change(uri, 2, [Edit{ text: '\n' + source }], .utf16)!
	stale := client.request(method, params)!
	assert (stale.outcome as RemoteError).code == -32801
	store.close(uri)!
	restored := client.result[WorkspaceSymbol[Range]](method, params)!
	assert restored == opened
	store.set_disk(uri, '\n' + source)!
	events := [lsp.FileEvent{uri, .changed}]
	client.session.documents.refresh_workspace(events)!
	changed := client.request(method, params)!
	assert (changed.outcome as RemoteError).code == -32801
}

fn test_workspace_symbol_resolve_rejects_missing_or_invalid_anchors() {
	mut client := protocol.Client.start('utf-16')!
	uri := 'untitled:invalid'
	client.open(uri, 1, 'struct Row {}')!
	method := 'workspaceSymbol/resolve'
	params := '{"name":"Row","kind":5,"location":{"uri":"${uri}"}}'
	missing := client.request(method, params)!
	assert (missing.outcome as RemoteError).code == -32602
	query := '{"query":"Row"}'
	ready := client.result[[]SymbolInformation]('workspace/symbol', query)!
	eager := json2.encode(ready[0])
	assert client.result[SymbolInformation](method, eager)! == ready[0]
}
