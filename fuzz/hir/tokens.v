module main

import encoding.utf8
import json2
import modules.analysis { Project, Source }
import modules.hir { Span }
import modules.lsp { SemanticCapabilities }
import modules.project { Module }
import modules.text { Encoding }
import modules.vfs { Store }
import rand
import modules.testkit.tokens { TokenModel, TokenDelta }

fn Campaign.semantic_tokens() ! {
	mut content := '/* 中😀\r\n\r\ncomment */\nconst value = 7\n'
	mut parameters := []int{}
	mut uses := []int{}
	for index in 0 .. rand.intn(8)! + 1 {
		content += 'fn f_${index}('
		parameters << content.len
		content += 'value int) { use('
		uses << content.len
		content += 'value)\ncb := fn ['
		uses << content.len
		content += 'value] () { use('
		uses << content.len
		content += 'value) } }\n'
	}
	capabilities := '{"requests":{"full":{"delta":true}},' +
		'"tokenTypes":["variable","parameter","function","keyword",' +
		'"comment","number"],"tokenModifiers":["declaration","readonly"],' +
		'"formats":["relative"]}'
	input := json2.decode_standard[SemanticCapabilities](capabilities)!
	options := input.options()!
	mut store := &Store{}
	id := store.open('untitled:semantic-model', 1, content)!
	view := store.view(id)!

	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[analysis.Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	highlights := tokens.highlights(snapshot, id, Span{0, content.len})!
	for point in parameters {
		selected := tokens.highlights(snapshot, id, Span{point, point + 1})!
		assert selected.len == 1
		assert selected[0].kind == .parameter
		assert selected[0].modifiers.has(.declaration)
	}
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		data := tokens.encode(options, highlights, view.text, encoding)!
		model := TokenModel{view.text, encoding}
		kinds := model.verify(data)
		provider := options.provider or { panic('missing provider') }
		legend := provider.legend.token_types
		parameter := u32(legend.index('parameter'))
		assert parameters.all(it in kinds && kinds[it] == parameter)
		assert uses.all(it in kinds && kinds[it] == parameter)
		Campaign.token_delta(data)!
	}
	mutated := Campaign.mutate(content)!
	if utf8.validate_str(mutated) {
		Campaign.token_text(mutated, options)!
	}
}

fn Campaign.token_delta(data []u32) ! {
	mut changed := data.clone()
	index := rand.intn(changed.len)!
	mutation := rand.intn(4)!
	if mutation & 1 != 0 { changed.delete(index) }
	if mutation & 2 != 0 { changed.insert(index, rand.u32()) }
	before, after := tokens.data(data), tokens.data(changed)
	delta := after.delta('new', before).decode[TokenDelta]()!
	assert delta.edits.len == int(changed != data)
	start, deleted, _ := tokens.changed_numbers(data, changed)
	mut rebuilt := data.clone()
	for edit in delta.edits {
		assert edit.start == start
		assert edit.delete_count == deleted
		rebuilt.delete_many(edit.start, edit.delete_count)
		rebuilt.insert(edit.start, edit.data)
	}
	assert rebuilt == changed
}

fn Campaign.token_text(content string, options lsp.TokenOptions) ! {
	mut store := &Store{}
	id := store.open('untitled:token-mutation', 1, content)!
	view := store.view(id)!

	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[analysis.Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	highlights := tokens.highlights(snapshot, id, Span{0, content.len})!
	data := tokens.encode(options, highlights, view.text, .utf16)!
	TokenModel{view.text, .utf16}.verify(data)
}
