module server

import json2
import modules.lsp { SemanticTokens, TokenDelta }
import modules.project { Membership, Module }
import modules.rpc { Codec, Payload, Response, RemoteError }
import modules.text { Edit, Encoding, Position, Range }
import modules.vfs { FileId, Store }

fn token_session(store &Store) &Session {
	mut session := Session.new(store)
	capability := '{"requests":{"full":{"delta":true},"range":true},' +
		'"tokenTypes":["type","struct","enum","interface","typeParameter",' +
		'"parameter","variable","property","enumMember","function",' +
		'"method","keyword","comment","string","number"],' +
		'"tokenModifiers":["declaration","readonly"],"formats":["relative"]}'
	packet := '{"jsonrpc":"2.0","id":1,"method":"initialize",' +
		'"params":{"capabilities":{"textDocument":{' +
		'"semanticTokens":${capability}}}}}'
	message := Codec{}.decode(packet) or { panic(err) }
	response := session.handle(message) as Response
	assert response.outcome is Payload
	assert response.encode().contains('"semanticTokensProvider"')
	session.state = .running
	return session
}

fn tokens_at(mut session Session, method string, uri string,
	extra string) Response {
	params := '{"textDocument":{"uri":${json2.encode(uri)}}${extra}}'
	packet := '{"jsonrpc":"2.0","id":"中😀","method":' +
		'"textDocument/semanticTokens/${method}","params":${params}}'
	return session.handle(Codec{}.decode(packet) or { panic(err) }) as Response
}

fn test_semantic_full_delta_and_range_reconstruct_after_edits() {
	mut store := Store.new()
	content := 'const value = 1\nfn f() { use(value) }'
	id := store.open('untitled:tokens', 1, content)!
	mut session := token_session(store)
	first := tokens_at(mut session, 'full', 'untitled:tokens', '')
	before := (first.outcome as Payload).decode[SemanticTokens]()!
	old_id := before.result_id?
	same := tokens_at(mut session, 'full/delta', 'untitled:tokens',
		',"previousResultId":${json2.encode(old_id)}')
	unchanged := (same.outcome as Payload).decode[TokenDelta]()!
	assert unchanged.edits.len == 0
	assert unchanged.result_id == old_id
	changed := '// 中😀\nconst value = 42\nfn f() { use(value) }'
	store.change('untitled:tokens', 2, [Edit{ text: changed }], .utf16)!
	response := tokens_at(mut session, 'full/delta', 'untitled:tokens',
		',"previousResultId":${json2.encode(old_id)}')
	delta := (response.outcome as Payload).decode[TokenDelta]()!
	mut rebuilt := before.data.clone()
	for edit in delta.edits {
		rebuilt.delete_many(edit.start, edit.delete_count)
		rebuilt.insert(edit.start, edit.data)
	}
	full := tokens_at(mut session, 'full', 'untitled:tokens', '')
	after := (full.outcome as Payload).decode[SemanticTokens]()!
	assert rebuilt == after.data
	assert delta.result_id == after.result_id?
	assert before.data != after.data
	view := store.view(id)!
	point := view.text.position(changed.last_index('value')?, .utf16)!
	end := Position{point.line, point.character + 5}
	range := ',"range":' + json2.encode(Range{point, end})
	ranged := tokens_at(mut session, 'range', view.uri, range)
	part := (ranged.outcome as Payload).decode[SemanticTokens]()!
	assert part.result_id == none
	assert part.data == [u32(point.line), u32(point.character), 5, 6, 2]
	cached := session.documents.tokens.entries[id].report
	assert cached.result_id == after.result_id
	stale := tokens_at(mut session, 'full/delta', view.uri,
		',"previousResultId":${json2.encode(old_id)}')
	fallback := (stale.outcome as Payload).decode[SemanticTokens]()!
	assert fallback.data == after.data
}

fn test_tokens_rebind_dependencies_and_reject_lost_sync_on_cache_hit() {
	mut store := Store.new()
	lib := store.open('untitled:lib', 1, 'pub struct Item {}')!
	app := store.open('untitled:app', 1, 'import lib\nfn f(x lib.Item) {}')!
	mut session := token_session(store)
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	session.set_modules(Membership.new(inputs)!)
	first := tokens_at(mut session, 'full', 'untitled:app', '')
	before := (first.outcome as Payload).decode[SemanticTokens]()!
	edit := Edit{ text: 'pub enum Item { one }' }
	store.change('untitled:lib', 2, [edit], .utf16)!
	response := tokens_at(mut session, 'full', 'untitled:app', '')
	after := (response.outcome as Payload).decode[SemanticTokens]()!
	assert before.data != after.data
	assert before.result_id != after.result_id
	session.documents.lost['untitled:lib'] = 3
	lost := tokens_at(mut session, 'full', 'untitled:app', '')
	assert (lost.outcome as RemoteError).code == -32801
	cached := session.documents.tokens.entries[app].report
	assert cached.result_id == after.result_id
}

fn test_semantic_cache_is_bounded_evicted_and_released_on_close() {
	mut store := Store.new()
	first := store.open('untitled:a', 1, 'const a = 1')!
	second := store.open('untitled:b', 1, 'const b = 2')!
	mut session := token_session(store)
	tokens_at(mut session, 'full', 'untitled:a', '')
	cost := session.documents.tokens.bytes
	session.set_token_budget(cost)!
	tokens_at(mut session, 'full', 'untitled:b', '')
	assert first !in session.documents.tokens.entries
	assert second in session.documents.tokens.entries
	assert session.documents.tokens.bytes <= cost
	packet := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:b"}}}'
	session.handle(Codec{}.decode(packet)!)
	assert session.documents.tokens.entries.len == 0
	assert session.documents.tokens.bytes == 0
	session.set_token_budget(0)!
	tokens_at(mut session, 'full', 'untitled:a', '')
	assert session.documents.tokens.entries.len == 0
	if _ := session.set_token_budget(-1) {
		assert false
	}
}

fn test_semantic_requests_validate_capabilities_ranges_and_unicode() {
	mut store := Store.new()
	store.open('untitled:tokens', 1, '/* 中😀 */ const x = 1')!
	mut session := token_session(store)
	invalid := [
		Position{0, 5},
		Position{2, 0},
		Position{-1, 0},
	]
	for start in invalid {
		range := Range{start, Position{0, 9}}
		extra := ',"range":' + json2.encode(range)
		response := tokens_at(mut session, 'range', 'untitled:tokens', extra)
		assert (response.outcome as RemoteError).code == -32602
	}
	missing := tokens_at(mut session, 'full/delta', 'untitled:tokens', '')
	assert (missing.outcome as RemoteError).code == -32602
	mut plain := Session.new(store)
	plain.state = .running
	unsupported := tokens_at(mut plain, 'full', 'untitled:tokens', '')
	assert (unsupported.outcome as RemoteError).code == -32600
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		mut fresh := token_session(store)
		fresh.documents.encoding = encoding
		response := tokens_at(mut fresh, 'full', 'untitled:tokens', '')
		report := (response.outcome as Payload).decode[SemanticTokens]()!
		expected := match encoding {
			.utf8 { u32(13) }
			.utf16 { 9 }
			.utf32 { 8 }
		}
		assert report.data[2] == expected
	}
}

fn test_token_cache_drops_results_when_module_membership_changes() {
	mut store := Store.new()
	lib := store.set_disk('file:///lib.v', 'pub struct Item {}')!
	app := store.open('untitled:app', 1, 'import lib\nfn f(x lib.Item) {}')!
	mut session := token_session(store)
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	session.set_modules(Membership.new(inputs)!)
	first := tokens_at(mut session, 'full', 'untitled:app', '')
	before := (first.outcome as Payload).decode[SemanticTokens]()!
	revision := store.view(app)!.revision
	changed := [Module[FileId]{'app', [app]}, Module[FileId]{'other', [lib]}]
	session.set_modules(Membership.new(changed)!)
	assert store.view(app)!.revision == revision
	assert session.documents.tokens.entries.len == 0
	extra := ',"previousResultId":${json2.encode(before.result_id?)}'
	response := tokens_at(mut session, 'full/delta', 'untitled:app', extra)
	after := (response.outcome as Payload).decode[SemanticTokens]()!
	assert after.data != before.data
	assert after.result_id != before.result_id
}
