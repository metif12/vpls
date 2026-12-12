module server

import modules.testkit.protocol
import json2
import modules.testkit.tokens { SemanticTokens, TokenDelta }
import modules.project { Module }
import modules.rpc { Codec, Payload, Response, RemoteError }
import modules.text { Edit, Encoding, Position, Range }
import modules.vfs { FileId, Store }

fn token_session(store &Store) &Session {
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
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
	mut store := &Store{}
	content := 'const value = 1\nfn f() { use(value) }'
	id := store.open('untitled:tokens', 1, content)!
	mut session := token_session(store)
	provider := session.documents.workspace_source
	mut workspace := provider as &protocol.Workspace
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
	memo := session.documents.tokens.entries[id] or {
		panic('missing tokens')
	}
	cached := memo.value
	assert cached.result_id == after.result_id?
	stale := tokens_at(mut session, 'full/delta', view.uri,
		',"previousResultId":${json2.encode(old_id)}')
	fallback := (stale.outcome as Payload).decode[SemanticTokens]()!
	assert fallback.data == after.data
}

fn test_tokens_rebind_dependencies_and_reject_lost_sync_on_cache_hit() {
	mut store := &Store{}
	library := 'pub struct Item {}\nfn helper() { _ = 1 }'
	lib := store.open('untitled:lib', 1, library)!
	app := store.open('untitled:app', 1, 'import lib\nfn f(x lib.Item) {}')!
	mut session := token_session(store)
	provider := session.documents.workspace_source
	mut workspace := provider as &protocol.Workspace
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	workspace.groups = [inputs]
	session.documents.projects.structure++
	first := tokens_at(mut session, 'full', 'untitled:app', '')
	before := (first.outcome as Payload).decode[SemanticTokens]()!
	body := Edit{ text: library.replace('1', '2') }
	store.change('untitled:lib', 2, [body], .utf16)!
	repeated := tokens_at(mut session, 'full', 'untitled:app', '')
	stable := (repeated.outcome as Payload).decode[SemanticTokens]()!
	assert stable.result_id == before.result_id
	edit := Edit{ text: 'pub enum Item { one }' }
	store.change('untitled:lib', 3, [edit], .utf16)!
	response := tokens_at(mut session, 'full', 'untitled:app', '')
	after := (response.outcome as Payload).decode[SemanticTokens]()!
	assert before.data != after.data
	assert before.result_id != after.result_id
	session.documents.lost[lib] = 3
	lost := tokens_at(mut session, 'full', 'untitled:app', '')
	assert (lost.outcome as RemoteError).code == -32801
	memo := session.documents.tokens.entries[app] or { panic('missing tokens') }
	cached := memo.value
	assert cached.result_id == after.result_id?
	range := Range{Position{}, Position{1, 100}}
	extra := ',"range":' + json2.encode(range)
	failed_range := tokens_at(mut session, 'range', 'untitled:app', extra)
	assert (failed_range.outcome as RemoteError).code == -32801
}

fn test_full_scope_token_ranges_reuse_the_budgeted_semantic_query() {
	mut store := &Store{}
	content := '/* 中😀 */\nconst value = 1\nfn f() { use(value) }'
	uri := 'untitled:shared-token-scope'
	id := store.open(uri, 1, content)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		mut session := token_session(store)
		provider := session.documents.workspace_source
		mut workspace := provider as &protocol.Workspace
		session.documents.encoding = encoding
		response := tokens_at(mut session, 'full', uri, '')
		complete := (response.outcome as Payload).decode[SemanticTokens]()!
		session.documents.files.release(id)
		assert session.documents.files.cached(id) == none
		span := Range{Position{}, Position{100, 0}}
		extra := ',"range":' + json2.encode(span)
		ranged := tokens_at(mut session, 'range', uri, extra)
		part := (ranged.outcome as Payload).decode[SemanticTokens]()!
		assert part.result_id == none
		assert part.data == complete.data
		assert session.documents.files.cached(id) == none
		memo := session.documents.tokens.entries[id] or {
			panic('missing tokens')
		}
		cached := memo.value
		assert cached.result_id == complete.result_id?
		budget := session.documents.tokens.budget
		session.documents.tokens.budget = 0
		session.documents.tokens.evict(0)
		uncached := tokens_at(mut session, 'range', uri, extra)
		fresh := (uncached.outcome as Payload).decode[SemanticTokens]()!
		assert fresh.data == complete.data
		assert fresh.result_id == none
		assert session.documents.tokens.entries.len == 0
		session.documents.tokens.budget = budget
		session.documents.tokens.evict(0)
		tokens_at(mut session, 'range', uri, extra)
		session.documents.files.release(id)
		reused := tokens_at(mut session, 'full', uri, '')
		result := (reused.outcome as Payload).decode[SemanticTokens]()!
		assert result.data == complete.data
		assert result.result_id != none
		assert session.documents.files.cached(id) == none
	}
}

fn test_semantic_cache_is_bounded_evicted_and_released_on_close() {
	mut store := &Store{}
	first := store.open('untitled:a', 1, 'const a = 1')!
	second := store.open('untitled:b', 1, 'const b = 2')!
	mut session := token_session(store)
	provider := session.documents.workspace_source
	mut workspace := provider as &protocol.Workspace
	tokens_at(mut session, 'full', 'untitled:a', '')
	cost := session.documents.tokens.cache.cost
	session.documents.tokens.budget = cost
	session.documents.tokens.evict(0)
	tokens_at(mut session, 'full', 'untitled:b', '')
	assert first !in session.documents.tokens.entries
	assert second in session.documents.tokens.entries
	assert session.documents.tokens.cache.cost <= cost
	packet := '{"jsonrpc":"2.0","method":"textDocument/didClose",' +
		'"params":{"textDocument":{"uri":"untitled:b"}}}'
	session.handle(Codec{}.decode(packet)!)
	assert session.documents.tokens.entries.len == 0
	assert session.documents.tokens.cache.cost == 0
	session.documents.tokens.budget = 0
	session.documents.tokens.evict(0)
	tokens_at(mut session, 'full', 'untitled:a', '')
	assert session.documents.tokens.entries.len == 0
}

fn test_semantic_requests_validate_capabilities_ranges_and_unicode() {
	mut store := &Store{}
	store.open('untitled:tokens', 1, '/* 中😀 */ const x = 1')!
	mut session := token_session(store)
	provider := session.documents.workspace_source
	mut workspace := provider as &protocol.Workspace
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
	mut plain_workspace := &protocol.Workspace{ store: store }
	mut plain := Session.new(store, plain_workspace)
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
	mut store := &Store{}
	lib := store.set_disk('file:///lib.v', 'pub struct Item {}')!
	app := store.open('untitled:app', 1, 'import lib\nfn f(x lib.Item) {}')!
	mut session := token_session(store)
	provider := session.documents.workspace_source
	mut workspace := provider as &protocol.Workspace
	inputs := [Module[FileId]{'app', [app]}, Module[FileId]{'lib', [lib]}]
	workspace.groups = [inputs]
	session.documents.projects.structure++
	first := tokens_at(mut session, 'full', 'untitled:app', '')
	before := (first.outcome as Payload).decode[SemanticTokens]()!
	revision := store.view(app)!.revision
	changed := [Module[FileId]{'app', [app]}, Module[FileId]{'other', [lib]}]
	workspace.groups = [changed]
	session.documents.projects.structure++
	assert store.view(app)!.revision == revision
	assert session.documents.tokens.entries.len == 1
	extra := ',"previousResultId":${json2.encode(before.result_id?)}'
	response := tokens_at(mut session, 'full/delta', 'untitled:app', extra)
	after := (response.outcome as Payload).decode[SemanticTokens]()!
	assert after.data != before.data
	assert after.result_id != before.result_id
}
