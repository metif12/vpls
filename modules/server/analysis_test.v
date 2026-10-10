module server

import modules.lsp
import modules.rpc { Codec, Payload }
import modules.text
import modules.vfs { Store }

fn test_analysis_reuses_snapshot_across_unrelated_revisions() {
	mut store := Store.new()
	id := store.open('untitled:a', 1, 'fn f() {}')!
	mut documents := Documents{ store: store }
	first := documents.analyze(store.view(id)!)!
	store.open('untitled:b', 1, 'fn g() {')!
	second := documents.analyze(store.view(id)!)!
	assert voidptr(first.file) == voidptr(second.file)
	assert first.result_id == second.result_id
	assert documents.analyses.len == 1
}

fn test_closed_disk_analysis_is_not_retained() {
	mut store := Store.new()
	id := store.set_disk('file:///disk.v', 'fn f() {')!
	mut documents := Documents{ store: store }
	first := documents.analyze(store.view(id)!)!
	second := documents.analyze(store.view(id)!)!
	assert first.result_id == second.result_id
	assert documents.analyses.len == 0
	store.set_disk('file:///disk.v', 'fn f() {}')!
	third := documents.analyze(store.view(id)!)!
	assert third.result_id != first.result_id
	assert first.file.diagnostics().len == 1
	assert third.file.diagnostics().len == 0
}

fn test_report_converts_unicode_ranges_in_all_encodings() {
	mut store := Store.new()
	id := store.open('untitled:a', 1, "fn f() { '😀中' § }")!
	mut documents := Documents{ store: store }
	analyzed := documents.analyze(store.view(id)!)!
	for encoding, character in {
		text.Encoding.utf8: 19
		.utf16:             15
		.utf32:             14
	} {
		report := analyzed.report(encoding)!
		items := report.items.filter(it.code == 'lexer.unexpected_character')
		assert items.len == 1
		item := items[0]
		assert item.range.start == text.Position{0, character}
		width := if encoding == .utf8 { 2 } else { 1 }
		assert item.range.end == text.Position{0, character + width}
		assert item.severity == 1
		assert item.source == 'vpls'
		encoded := Payload.from(report)
		assert encoded.decode[lsp.FullDiagnosticReport]()! == report
	}
}

fn test_sync_retains_reparse_input_and_evicts_lost_or_closed_analysis() {
	mut store := Store.new()
	id := store.open('untitled:a', 1, 'fn f() {}')!
	mut documents := Documents{ store: store }
	first := documents.analyze(store.view(id)!)!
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
			assert documents.analyses.len == 0
			continue
		}
		cached := documents.analyses[id]!
		assert voidptr(cached.file) == voidptr(first.file)
		if version == 2 { continue }
		updated := documents.analyze(store.view(id)!)!
		assert updated.file != first.file
		assert updated.file.diagnostics().len > 0
	}
	assert first.file.diagnostics().len == 0
	assert documents.lost['untitled:a'] == 4
	identifier := lsp.DocumentIdentifier{ uri: 'untitled:a' }
	params := Payload.from(lsp.DidCloseParams{ text_document: identifier })
	note := rpc.Notification{'textDocument/didClose', params}
	documents.synchronize(note)!
	assert documents.analyses.len == 0
	assert documents.lost.len == 0
}

fn test_round_trip_edit_replaces_snapshot_even_when_text_is_equal() {
	mut store := Store.new()
	id := store.open('untitled:a', 1, 'fn f() {}')!
	mut documents := Documents{ store: store }
	before := documents.analyze(store.view(id)!)!
	raw := '{"textDocument":{"uri":"untitled:a","version":2},' +
		'"contentChanges":[{"text":"fn f() {"},{"text":"fn f() {}"}]}'
	packet := '{"jsonrpc":"2.0","method":"textDocument/didChange",' +
		'"params":${raw}}'
	note := Codec{}.decode(packet)! as rpc.Notification
	documents.synchronize(note)!
	assert documents.analyses[id]!.file == before.file
	after := documents.analyze(store.view(id)!)!
	assert after.file.syntax == before.file.syntax
	assert voidptr(before.file.text) != voidptr(after.file.text)
	assert before.file.text.content == after.file.text.content
	assert before.result_id != after.result_id
}

fn test_close_releases_cached_analysis_without_invalidating_readers() {
	mut store := Store.new()
	id := store.open('untitled:a', 1, 'fn f() {')!
	mut documents := Documents{ store: store }
	before := documents.analyze(store.view(id)!)!
	identifier := lsp.DocumentIdentifier{ uri: 'untitled:a' }
	params := Payload.from(lsp.DidCloseParams{ text_document: identifier })
	note := rpc.Notification{'textDocument/didClose', params}
	documents.synchronize(note)!
	assert documents.analyses.len == 0
	if _ := documents.view('untitled:a') {
		assert false
	} else {
		assert err is rpc.Fault
		assert err.code() == int(rpc.Code.invalid_params)
	}
	assert before.file.diagnostics().len == 1
	assert before.file.syntax.tree.root().text() == 'fn f() {'
}
