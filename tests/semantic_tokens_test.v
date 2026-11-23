module main

import modules.testkit.tokens { TokenDelta }
import modules.testkit.semantic
import json2
import modules.analysis { Project, Source }
import modules.hir { Span }
import modules.lsp { SemanticCapabilities }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { Store }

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
	parsed := semantic.file(.file, view.text)!
	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs, none)!
	range := Span{0, content.len}
	old := tokens.highlights(before, id, range)!
	changed := '// 中😀\r\n' + content.replace('value int', 'other int')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	file := semantic.file(.file, current.text)!
	updated := registry.source(current)!
	updated_module := Module[Source]{'app', [updated]}
	after := Project.new(current.revision, [updated_module], none)!
	mut fresh_registry := analysis.Files.new(store)
	fresh := fresh_registry.source(current)!
	fresh_module := Module[Source]{'app', [fresh]}
	cold := Project.new(current.revision, [fresh_module], none)!
	span := Span{0, changed.len}
	warm := tokens.highlights(after, id, span)!
	assert warm == tokens.highlights(cold, id, span)!
	assert old == tokens.highlights(before, id, range)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		previous := tokens.encode(options, old, view.text, encoding)!
		latest := tokens.encode(options, warm, current.text, encoding)!
		before_tokens := tokens.data(previous)
		after_tokens := tokens.data(latest)
		payload := after_tokens.delta('second', before_tokens)
		delta := payload.decode[TokenDelta]()!
		mut rebuilt := previous.clone()
		for edit in delta.edits {
			rebuilt.delete_many(edit.start, edit.delete_count)
			rebuilt.insert(edit.start, edit.data)
		}
		assert rebuilt == latest
	}
	if _ := tokens.highlights(before, id, span) {
		assert false
	}
	store.close(view.uri)!
	assert tokens.highlights(before, id, range)! == old
}
