module main

import modules.analysis { Project, Source }
import modules.project { Module }
import modules.vfs { Store }
import rand
import encoding.utf8

fn Campaign.hovers() ! {
	newline := if rand.intn(2)! == 0 { '\n' } else { '\r\n' }
	count := rand.intn(12)! + 1
	mut content := ''
	mut expected := map[int]string{}
	mut docs := map[int]string{}
	for index in 0 .. count {
		name := 'read_${index}'
		documentation := 'Entry ${index} 中😀.'
		separate := rand.intn(3)! == 0
		content += '// ${documentation}' + newline
		content += if separate { newline } else { '' }
		signature := 'fn ${name}[T](value T) T'
		point := content.len + 3
		expected[point] = signature
		docs[point] = if separate { '' } else { documentation }
		content += signature + ' { return value }' + newline
	}
	content += 'fn use() {' + newline
	for index, declaration in expected.keys() {
		point := content.len
		content += 'read_${index}[int](1)' + newline
		expected[point] = expected[declaration]
		docs[point] = docs[declaration]
	}
	content += '}'
	mut store := &Store{}
	id := store.open('untitled:hover-model', 1, content)!
	view := store.view(id)!
	mut registry := analysis.Files.new(store)
	source := registry.source(view)!
	inputs := [Module[analysis.Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	for point, signature in expected {
		hover := snapshot.hover(id, point) or { panic(content) }
		assert hover.signature == signature, content
		assert hover.doc_lines().join('\n') == docs[point], content
		assert hover.range.start == point
	}
	mutated := Campaign.mutate(content)!
	if utf8.validate_str(mutated) {
		Campaign.project_text(mutated)!
	}
}
