module server

import json2
import modules.analysis { SymbolQuery }
import modules.lsp { SymbolInformation }
import modules.project { Membership, Module }
import modules.rpc { Codec, Payload, RemoteError, Response }
import modules.text { Encoding, Edit }
import modules.vfs { FileId, Store }

fn workspace_at(mut session Session, query string) Response {
	packet := '{"jsonrpc":"2.0","id":7,"method":"workspace/symbol",' +
		'"params":{"query":${json2.encode(query)}}}'
	return session.handle(Codec{}.decode(packet) or { panic(err) }) as Response
}

fn test_workspace_symbols_use_membership_ordered_uris_and_no_body_binding() {
	mut store := Store.new()
	z := store.set_disk('file:///z.v', 'struct Row { cell int }')!
	a := store.set_disk('file:///a.v', 'fn row() { type Hidden = int }')!
	store.open('untitled:outside', 1, 'struct Outside {}')!
	mut session := Session.new(store)
	session.state = .running
	modules := [Module[FileId]{'app', [z, a]}]
	session.set_modules(Membership.new(modules)!)
	result := workspace_at(mut session, '')
	items := (result.outcome as Payload).decode[[]SymbolInformation]()!
	assert items.map(it.name) == ['row', 'Row', 'cell']
	uris := ['file:///a.v', 'file:///z.v', 'file:///z.v']
	assert items.map(it.location.uri) == uris
	assert items[2].container_name? == 'Row'
	assert session.documents.semantics.cached == none
	assert session.documents.semantics.registries.len == 0
	assert session.documents.analyses.len == 0
	selected := workspace_at(mut session, 'ROW')
	matches := (selected.outcome as Payload).decode[[]SymbolInformation]()!
	assert matches.map(it.name) == ['row', 'Row']
	assert session.documents.symbols.entries.len == 2
	session.set_modules(Membership.new([]Module[FileId]{})!)
	assert session.documents.symbols.entries.len == 0
	remaining := session.workspace_matches(SymbolQuery.new(''))!
	assert remaining.map(it.name) == ['Outside']
}

fn test_workspace_symbols_negotiate_kinds_and_convert_positions() {
	mut store := Store.new()
	content := '/* 中😀 */ struct Row { cell int }'
	id := store.open('untitled:symbols', 1, content)!
	mut session := Session.new(store)
	packet := '{"jsonrpc":"2.0","id":0,"method":"initialize",' +
		'"params":{"capabilities":{"workspace":{' +
		'"symbol":{"symbolKind":{"valueSet":[23]}}},' +
		'"textDocument":{"documentSymbol":{"symbolKind":{"valueSet":[8]}}}}}}'
	response := session.handle(Codec{}.decode(packet)!) as Response
	assert response.encode().contains('"workspaceSymbolProvider":true')
	assert session.symbols.document.kind(23, 5) == 8
	session.state = .running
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
	mut store := Store.new()
	uri := 'file:///changes.v'
	id := store.set_disk(uri, 'struct Disk {}')!
	mut session := Session.new(store)
	session.state = .running
	input := Module[FileId]{'app', [id]}
	session.set_modules(Membership.new([input])!)
	query := SymbolQuery.new('')
	old := session.workspace_matches(query)!
	assert old[0].name == 'Disk'
	before := session.documents.symbols.entries[id] or { panic('missing') }
	store.open(uri, 1, 'struct Overlay {}')!
	assert session.workspace_matches(query)![0].name == 'Overlay'
	store.change(uri, 2, [Edit{ text: 'struct Edited {}' }], .utf16)!
	assert session.workspace_matches(query)![0].name == 'Edited'
	store.close(uri)!
	assert session.workspace_matches(query)![0].name == 'Disk'
	store.set_disk(uri, 'struct Latest {}')!
	assert session.workspace_matches(query)![0].name == 'Latest'
	assert old[0].name == 'Disk'
	assert before.rows[0].name == 'Disk'
	assert before.text.content == 'struct Disk {}'
	session.documents.lost[uri] = 3
	lost := workspace_at(mut session, 'no match')
	assert (lost.outcome as RemoteError).code == -32801
	session.documents.lost.clear()
	store.remove_disk(uri)
	missing := workspace_at(mut session, '')
	assert (missing.outcome as RemoteError).code == -32801
}

fn test_workspace_symbol_budget_does_not_limit_results_or_retain_history() {
	mut store := Store.new()
	id := store.open('untitled:budget', 1, 'struct Before {}')!
	mut session := Session.new(store)
	session.state = .running
	query := SymbolQuery.new('')
	warm := session.workspace_matches(query)!
	view := store.view(id)!
	rows := session.documents.symbol_rows(view)!
	reused := session.documents.symbol_rows(view)!
	assert rows.data == reused.data
	cost := session.documents.symbols.bytes
	assert cost > 0
	for budget in [0, cost - 1, cost, cost * 2] {
		session.set_symbol_budget(budget)!
		assert session.workspace_matches(query)! == warm
		assert session.documents.symbols.bytes <= budget
	}
	store.open('untitled:second', 1, 'struct Second {}')!
	session.set_symbol_budget(cost)!
	assert session.workspace_matches(query)!.len == 2
	assert session.documents.symbols.bytes <= cost
	for version in 2 .. 30 {
		edit := Edit{ text: 'struct Version${version} {}' }
		store.change(view.uri, version, [edit], .utf16)!
		assert session.workspace_matches(query)!.len == 2
		assert session.documents.symbols.bytes <= cost
	}
	if _ := session.set_symbol_budget(-1) {
		assert false
	}
}

fn test_workspace_symbols_validate_query_and_lifecycle() {
	mut session := Session.new(Store.new())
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

fn test_symbol_cache_retires_payloads_and_charges_churn_until_reset() {
	mut store := Store.new()
	id := store.open('untitled:churn', 1, 'struct Item {}')!
	mut session := Session.new(store)
	session.state = .running
	view := store.view(id)!
	session.documents.symbol_rows(view)!
	cost := session.documents.symbols.bytes
	session.set_symbol_budget(cost * 2)!
	for _ in 0 .. 100 {
		session.documents.symbol_rows(view)!
		assert session.documents.symbols.bytes <= cost * 2
		session.documents.forget(id)
		assert session.documents.symbols.entries.len == 0
		assert session.documents.symbols.bytes >= cost
	}
}
