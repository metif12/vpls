module main

import modules.testkit.tokens { Highlights, TokenModel, TokenDelta }
import json2
import modules.analysis
import modules.hir { Span }
import modules.lsp { SemanticCapabilities }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { FileId, Store }

fn test_semantic_tokens_retain_old_snapshots_and_match_cold_after_edits() {
	capability := '{"requests":{"full":{"delta":true}},' +
		'"tokenTypes":["variable","parameter","typeParameter",' +
		'"struct","method","property","function","keyword","comment"],' +
		'"tokenModifiers":["declaration","readonly"],"formats":["relative"]}'
	input := json2.decode_standard[SemanticCapabilities](capability)!
	options := input.options()!
	content := 'struct Box { value int }\n' +
		'fn (b Box) read() int { return b.value }\n' +
		'fn f[T](x Box, y T) { value := x.read()\n' +
		'cb := fn [value] () { use(value) }\n{ value := y\nuse(value) } }'
	mut store := &Store{}
	id := store.open('untitled:tokens', 1, content)!
	view := store.view(id)!
	mut files := analysis.Files.new(store)
	inputs := [Module[FileId]{'app', [id]}]
	before := files.snapshot(inputs, none)!
	range := Span{0, content.len}
	old := Highlights.read(before, id, range)!
	changed := '// 中😀\r\n' + content.replace('value int', 'other int')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	after := files.snapshot(inputs, none)!
	mut fresh := analysis.Files.new(store)
	cold := fresh.snapshot(inputs, none)!
	span := Span{0, changed.len}
	warm := Highlights.read(after, id, span)!
	assert warm == Highlights.read(cold, id, span)!
	assert old == Highlights.read(before, id, range)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		previous := TokenModel{view.text, encoding}.encode(options, old)!
		latest := TokenModel{current.text, encoding}.encode(options, warm)!
		TokenDelta.check(previous, latest)!
	}
	if _ := Highlights.read(before, id, span) {
		assert false
	}
	store.close(view.uri)!
	assert Highlights.read(before, id, range)! == old
}
