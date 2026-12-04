module server

import modules.testkit.protocol
import modules.lsp
import modules.rpc { Codec, Payload }
import modules.text
import modules.vfs { Store }

fn test_analysis_reuses_snapshot_across_unrelated_revisions() {
	mut store := &Store{}
	id := store.open('untitled:a', 1, 'fn f() {}')!
	mut documents := Documents.new(store, protocol.Workspace{ store: store })
	first := documents.files.parse(store.view(id)!, .file)!
	store.open('untitled:b', 1, 'fn g() {')!
	second := documents.files.parse(store.view(id)!, .file)!
	assert voidptr(first.syntax) == voidptr(second.syntax)
	assert voidptr(first.text) == voidptr(second.text)
	assert documents.files.len() == 1
}

fn test_closed_disk_analysis_reuses_queries_until_released() {
	mut store := &Store{}
	id := store.set_disk('file:///disk.v', 'fn f() {')!
	mut documents := Documents.new(store, protocol.Workspace{ store: store })
	first := documents.files.parse(store.view(id)!, .file)!
	second := documents.files.parse(store.view(id)!, .file)!
	assert voidptr(first.text) == voidptr(second.text)
	assert documents.files.len() == 1
	assert voidptr(first.syntax) == voidptr(second.syntax)
	store.set_disk('file:///disk.v', 'fn f() {}')!
	third := documents.files.parse(store.view(id)!, .file)!
	assert voidptr(third.text) != voidptr(first.text)
	assert (first.syntax.lexical.len + first.syntax.diagnostics.len) == 1
	assert (third.syntax.lexical.len + third.syntax.diagnostics.len) == 0
}

fn test_report_converts_unicode_ranges_in_all_encodings() {
	mut store := &Store{}
	id := store.open('untitled:a', 1, "fn f() { '😀中' § }")!
	mut session_workspace := &protocol.Workspace{ store: store }
	mut session := Session.new(store, session_workspace)
	identifier := lsp.DocumentIdentifier{ uri: store.view(id)!.uri }
	params := lsp.DiagnosticParams{ text_document: identifier }
	request := rpc.Request{
		id:     rpc.Id(i32(1))
		method: 'textDocument/diagnostic'
		params: Payload.from(params)
	}
	for encoding, character in {
		text.Encoding.utf8: 19
		.utf16:             15
		.utf32:             14
	} {
		session.documents.encoding = encoding
		payload := session.diagnostic(Call{ Request: request })!
		report := payload.decode[lsp.DiagnosticReport]()!
		items := report.items?.filter(it.code == 'lexer.unexpected_character')
		assert items.len == 1
		item := items[0]
		assert item.range.start == text.Position{0, character}
		width := if encoding == .utf8 { 2 } else { 1 }
		assert item.range.end == text.Position{0, character + width}
		assert item.severity == 1
		assert item.source == 'vpls'
		encoded := Payload.from(report)
		assert encoded.decode[lsp.DiagnosticReport]()! == report
	}
}

fn test_sync_retains_reparse_input_and_evicts_lost_or_closed_analysis() {
	mut store := &Store{}
	id := store.open('untitled:a', 1, 'fn f() {}')!
	mut documents := Documents.new(store, protocol.Workspace{ store: store })
	first := documents.files.parse(store.view(id)!, .file)!
	for version, changes in {
		2: '[]'
		3: '[{"text":"fn f() {"}]'
		4: '[{}]'
	} {
		raw := '{"textDocument":{"uri":"untitled:a","version":${version}},' +
			'"contentChanges":${changes}}'
		packet := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
			'"params":${raw}}'
		note := Codec{}.decode(packet)! as rpc.Notification
		documents.synchronize(note) or { assert version == 4 }
		if version == 4 {
			assert documents.files.len() == 0
			continue
		}
		cached := documents.files.cached(id)?
		assert voidptr(cached) == voidptr(first.syntax)
		if version == 2 {
			continue
		}
		updated := documents.files.parse(store.view(id)!, .file)!
		assert updated != first
		assert (updated.syntax.lexical.len + updated.syntax.diagnostics.len) > 0
	}
	assert (first.syntax.lexical.len + first.syntax.diagnostics.len) == 0
	assert documents.lost[id] == 4
	identifier := lsp.DocumentIdentifier{ uri: 'untitled:a' }
	params := Payload.from(lsp.DocumentParams{ text_document: identifier })
	note := rpc.Notification{'textDocument/didClose', params}
	documents.synchronize(note)!
	assert documents.files.len() == 0
	assert documents.lost.len == 0
}

fn test_round_trip_edit_replaces_snapshot_even_when_text_is_equal() {
	mut store := &Store{}
	id := store.open('untitled:a', 1, 'fn f() {}')!
	mut documents := Documents.new(store, protocol.Workspace{ store: store })
	before := documents.files.parse(store.view(id)!, .file)!
	before_revision := documents.files.inspect(store.view(id)!)!.changed_at
	raw := '{"textDocument":{"uri":"untitled:a","version":2},' +
		'"contentChanges":[{"text":"fn f() {"},{"text":"fn f() {}"}]}'
	packet := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":${raw}}'
	note := Codec{}.decode(packet)! as rpc.Notification
	documents.synchronize(note)!
	cached := documents.files.cached(id)?
	assert voidptr(cached) == voidptr(before.syntax)
	after := documents.files.parse(store.view(id)!, .file)!
	assert after.syntax == before.syntax
	assert voidptr(before.text) != voidptr(after.text)
	assert before.text.content == after.text.content
	updated := documents.files.inspect(store.view(id)!)!
	assert updated.changed_at != before_revision
}

fn test_close_releases_cached_analysis_without_invalidating_readers() {
	mut store := &Store{}
	id := store.open('untitled:a', 1, 'fn f() {')!
	mut documents := Documents.new(store, protocol.Workspace{ store: store })
	view := store.view(id)!
	cache := documents.projects
	project := documents.project(view)!
	before := documents.files.parse(view, .file)!
	identifier := lsp.DocumentIdentifier{ uri: 'untitled:a' }
	params := Payload.from(lsp.DocumentParams{ text_document: identifier })
	note := rpc.Notification{'textDocument/didClose', params}
	documents.synchronize(note)!
	assert documents.files.len() == 0
	assert cache.cached(id) == none
	assert project.source(id)?.view.text == before.text
	if _ := documents.view('untitled:a') {
		assert false
	} else {
		assert err is rpc.Fault
		assert err.code() == int(rpc.Code.invalid_params)
	}
	assert (before.syntax.lexical.len + before.syntax.diagnostics.len) == 1
	assert before.syntax.tree.root().text() == 'fn f() {'
}
