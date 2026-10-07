module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { Store }
import rand
import encoding.utf8

fn Campaign.type_definitions() ! {
	count := rand.intn(16)! + 1
	newline := if rand.intn(2)! == 0 { '\n' } else { '\r\n' }
	mut content := '// 中😀' + newline
	mut targets := []int{cap: count}
	for slot in 0 .. count {
		targets << content.len + 7
		content += 'struct Type${slot} {}' + newline
	}
	content += 'fn f() {' + newline
	mut expected := map[int]int{}
	mut model := []int{cap: count}
	for slot in 0 .. count {
		choice := rand.intn(count)!
		previous := if slot > 0 { rand.intn(slot)! } else { 0 }
		reuse := slot > 0 && rand.intn(2)! == 0
		typ := if reuse { model[previous] } else { choice }
		model << typ
		expected[content.len] = targets[typ]
		shape := rand.intn(3)!
		constructed := match shape {
			0 { 'Type${choice}{}' }
			1 { '&(Type${choice}{})' }
			else { '[]Type${choice}{}' }
		}
		value := if reuse { 'local${previous}' } else { constructed }
		content += 'local${slot} := ${value}' + newline
	}
	for slot in 0 .. count {
		content += 'use('
		expected[content.len] = targets[model[slot]]
		content += 'local${slot})' + newline
	}
	content += '}'
	mut store := Store.new()
	id := store.open('untitled:type-model', 1, content)!
	view := store.view(id)!
	mut registry := Registry.new(id)
	file := File.new(view.text)!
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	for point, target in expected {
		link := snapshot.type_definition(id, point) or { panic(content) }
		assert link.source.start == point, content
		assert link.target.selection.start == target, content
		assert link.target.symbol.owner.file == id
	}
	mutated := Campaign.mutate(content.bytes())!.bytestr()
	if utf8.validate_str(mutated) {
		Campaign.type_definition_mutation(mutated)!
	}
}

fn Campaign.type_definition_mutation(content string) ! {
	mut store := Store.new()
	id := store.open('untitled:type-mutated', 1, content)!
	view := store.view(id)!
	mut registry := Registry.new(id)
	file := File.new(view.text)!
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	for offset in 0 .. content.len {
		link := snapshot.type_definition(id, offset) or { continue }
		assert link.source.start <= offset
		assert offset < link.source.end
		assert link.target.range().start <= link.target.selection.start
		assert link.target.selection.end <= link.target.range().end
		assert link.target.range().end <= content.len
	}
}
