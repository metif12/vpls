module main

import modules.analysis { Project, Source }
import modules.testkit.semantic { ProjectModel }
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
	snapshot, id := ProjectModel.single(content)!
	for point, target in expected {
		link := snapshot.type_definition(id, point) or { panic(content) }
		assert link.source.start == point, content
		assert link.target.selection.start == target, content
		assert link.target.symbol.owner.file == id
	}
	mutated := Campaign.mutate(content)!
	if utf8.validate_str(mutated) {
		Campaign.type_definition_mutation(mutated)!
	}
}

fn Campaign.type_definition_mutation(content string) ! {
	snapshot, id := ProjectModel.single(content)!
	for offset in 0 .. content.len {
		link := snapshot.type_definition(id, offset) or { continue }
		assert link.source.start <= offset
		assert offset < link.source.end
		assert link.target.range.start <= link.target.selection.start
		assert link.target.selection.end <= link.target.range.end
		assert link.target.range.end <= content.len
	}
}

fn Campaign.external_type_definitions() ! {
	count := rand.intn(8)! + 1
	mut library := ''
	mut fields := ''
	mut content := 'import lib as api\nfn f(box api.Box) {\n'
	mut expected := map[int]int{}
	for slot in 0 .. count {
		alias := rand.intn(2)! == 0
		prefix := if alias { 'pub type ' } else { 'pub struct ' }
		suffix := if alias { ' = Row' } else { ' {}' }
		target := library.len + prefix.len
		library += '${prefix}Item${slot}${suffix}\n'
		fields += 'field${slot} Item${slot}\n'
		expected[content.len + 4] = target
		content += 'box.field${slot}\n'
	}
	library += 'pub struct Row {}\npub struct Box {\npub:\n${fields}}'
	content += '}'
	mut store := &Store{}
	app := store.open('untitled:external-model', 1, content)!
	lib := store.set_disk('file:///library.v', library)!
	mut app_registry := analysis.Files.new(store)
	mut lib_registry := analysis.Files.new(store)
	view := store.view(app)!
	source := app_registry.source(view)!
	dependency := store.view(lib)!
	external := lib_registry.source(dependency)!
	inputs := [
		Module[Source]{'app', [source]},
		Module[Source]{'lib', [external]},
	]
	before := Project.new(view.revision, inputs, none)!
	shift := '// 中😀\n'.repeat(rand.intn(4)! + 1)
	store.set_disk(dependency.uri, shift + library)!
	current := store.view(lib)!
	updated := lib_registry.source(current)!
	unchanged := app_registry.source(store.view(app)!)!
	after_inputs := [
		Module[Source]{'app', [unchanged]},
		Module[Source]{'lib', [updated]},
	]
	after := Project.new(current.revision, after_inputs, before)!
	cold := Project.new(current.revision, after_inputs, none)!
	for point, target in expected {
		old := before.type_definition(app, point) or { panic(content) }
		assert old.target.symbol.owner.file == lib
		assert old.target.selection.start == target
		link := after.type_definition(app, point) or { panic(content) }
		assert link.target.symbol.owner.file == lib
		assert link.target.selection.start == target + shift.len
		expected_link := cold.type_definition(app, point) or { panic(content) }
		assert link == expected_link
		old_link := before.type_definition(app, point) or { panic(content) }
		assert old_link == old
	}
}

fn Campaign.interface_implementations() ! {
	results := ['int', 'string', '!int', '[]u8']
	required := results[rand.intn(results.len)!]
	count := 1 + rand.intn(12)!
	mut content := 'interface Reader { read() ${required} }\n'
	mut expected := []int{}
	for slot in 0 .. count {
		typ := results[rand.intn(results.len)!]
		if typ == required { expected << content.len + 'struct '.len }
		name := 'Impl${slot}'
		content += 'struct ${name} {}\nfn (v ${name}) read() ${typ} {}\n'
	}
	snapshot, id := ProjectModel.single(content)!
	point := 'interface '.len
	query := snapshot.implementation_at(id, point) or { panic(content) }
	mut found := []int{}
	for target in snapshot.implementations(query)! {
		hit := snapshot.declared(target.symbol()) or { panic(content) }
		found << hit.selection.start
	}
	assert found == expected, content
}
