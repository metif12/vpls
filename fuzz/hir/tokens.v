module main

import encoding.utf8
import json2
import modules.analysis { File, Project, Source }
import modules.hir { Registry, Span }
import modules.lsp { SemanticCapabilities, TokenDelta }
import modules.project { Module }
import modules.text { Encoding }
import modules.vfs { Store }
import rand
import modules.testkit.tokens { TokenModel }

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
	options := json2.decode[SemanticCapabilities](capabilities)!.options()!
	mut store := Store.new()
	id := store.open('untitled:semantic-model', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	highlights := snapshot.highlights(id, file, Span{0, content.len})!
	for point in parameters {
		selected := snapshot.highlights(id, file, Span{point, point + 1})!
		assert selected.len == 1
		assert selected[0].kind == .parameter
		assert selected[0].modifiers.has(.declaration)
	}
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		data := options.encode(highlights, view.text, encoding)!
		model := TokenModel{view.text, encoding}
		kinds := model.verify(data)
		provider := options.provider or { panic('missing provider') }
		legend := provider.legend.token_types
		parameter := u32(legend.index('parameter'))
		assert parameters.all(it in kinds && kinds[it] == parameter)
		assert uses.all(it in kinds && kinds[it] == parameter)
		mut replacement := data.clone()
		index := rand.intn(replacement.len)!
		replacement[index] = u32(rand.intn(100)!)
		delta := TokenDelta.between('new', data, replacement)
		mut rebuilt := data.clone()
		for edit in delta.edits {
			rebuilt.delete_many(edit.start, edit.delete_count)
			rebuilt.insert(edit.start, edit.data)
		}
		assert rebuilt == replacement
	}
	mutated := Campaign.mutate(content.bytes())!.bytestr()
	if utf8.validate_str(mutated) {
		Campaign.token_text(mutated, options)!
	}
}

fn Campaign.token_text(content string, options lsp.TokenOptions) ! {
	mut store := Store.new()
	id := store.open('untitled:token-mutation', 1, content)!
	view := store.view(id)!
	file := File.new(view.text)!
	mut registry := Registry.new(id)
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	highlights := snapshot.highlights(id, file, Span{0, content.len})!
	data := options.encode(highlights, view.text, .utf16)!
	TokenModel{view.text, .utf16}.verify(data)
}
