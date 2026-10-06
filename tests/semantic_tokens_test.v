module main

import json2
import modules.analysis { File, Project, Source }
import modules.hir { Registry, Span }
import modules.lsp { SemanticCapabilities, TokenDelta }
import modules.project { Module }
import modules.text { Edit, Encoding }
import modules.vfs { Store }

fn test_semantic_tokens_retain_old_snapshots_and_match_cold_after_edits() {
	capability := '{"requests":{"full":{"delta":true}},' +
		'"tokenTypes":["variable","parameter","typeParameter",' +
		'"struct","method","property","function","keyword","comment"],' +
		'"tokenModifiers":["declaration","readonly"],"formats":["relative"]}'
	options := json2.decode[SemanticCapabilities](capability)!.options()!
	content := 'struct Box { value int }\n' +
		'fn (b Box) read() int { return b.value }\n' +
		'fn f[T](x Box, y T) { value := x.read()\n' +
		'cb := fn [value] () { use(value) }\n{ value := y\nuse(value) } }'
	mut store := Store.new()
	id := store.open('untitled:tokens', 1, content)!
	view := store.view(id)!
	parsed := File.new(view.text)!
	mut registry := Registry.new(id)
	source := parsed.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs)!
	range := Span{0, content.len}
	old := before.highlights(id, parsed, range)!
	changed := '// 中😀\r\n' + content.replace('value int', 'other int')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	file := File.new(current.text)!
	updated := file.source(current, mut registry)!
	after := Project.new(current.revision, [Module[Source]{'app', [updated]}])!
	mut fresh_registry := Registry.new(id)
	fresh := file.source(current, mut fresh_registry)!
	cold := Project.new(current.revision, [Module[Source]{'app', [fresh]}])!
	span := Span{0, changed.len}
	warm := after.highlights(id, file, span)!
	assert warm == cold.highlights(id, file, span)!
	assert old == before.highlights(id, parsed, range)!
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		previous := options.encode(old, view.text, encoding)!
		latest := options.encode(warm, current.text, encoding)!
		delta := TokenDelta.between('second', previous, latest)
		mut rebuilt := previous.clone()
		for edit in delta.edits {
			rebuilt.delete_many(edit.start, edit.delete_count)
			rebuilt.insert(edit.start, edit.data)
		}
		assert rebuilt == latest
	}
	if _ := before.highlights(id, file, span) {
		assert false
	}
	store.close(view.uri)!
	assert before.highlights(id, parsed, range)! == old
}
