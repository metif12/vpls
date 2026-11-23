module main

import modules.parser { EntryPoint }
import modules.hir { Index, Registry, Surface }
import modules.testkit.semantic { ItemModel }
import modules.vfs { FileId }
import modules.syntax { Tree }
import os
import rand

fn Campaign.declaration_items() ! {
	mut revisions := parser.ParseBuffer{}
	count := rand.intn(12)! + 1
	mut declarations := []string{}
	mut expected := []string{}
	for index in 0 .. count {
		name := 'f${index}'
		typ := ['int', 'string', '?[]int', 'fn (int) bool'][rand.intn(4)!]
		declarations << 'fn ${name}(value ${typ}) { call(value) }'
		expected << name
	}
	source := declarations.join('\n')
	file := EntryPoint.file.source(source)!
	surface := Surface.lower(file.tree)
	assert surface.items.len == expected.len
	for slot, item in surface.items {
		assert item.names == [expected[slot]]
		assert item.parent == -1
	}
	model := ItemModel{file.tree}
	model.verify(surface)
	before := model.identities(surface)!
	Campaign.item_identity_edit(file.tree, before)!
	mut registry := Registry{ file: FileId(0) }
	retained := registry.revise(file.tree)
	changed := '// 中😀\n' + source.replace('call(value)', 'other(value, 1)')
	updated := EntryPoint.file.source(changed)!
	after := registry.revise(updated.tree)
	assert before.surface.items == after.surface.items
	assert retained.same_declarations(after)
	assert retained.surface.items.data == after.surface.items.data
	assert retained.surface.origins == surface.origins
	mutated := Campaign.mutate(source)!
	recovered := EntryPoint.file.source(mutated)!
	recovery := ItemModel{recovered.tree}
	recovery.verify(Surface.lower(recovered.tree))
	recovery.identities(Surface.lower(recovered.tree))!
	forms := [changed, mutated, 'fn inserted() {}\n' + changed]
	for content in forms {
		revised := revisions.revise(file, content)!
		actual := surface.revise(file.tree, revised.tree)
		expected_surface := Surface.lower(revised.tree)
		ItemModel.compare(actual, expected_surface)
		assert actual.origins == expected_surface.origins, content
		original := Surface.lower(file.tree)
		ItemModel.compare(surface, original)
		assert surface.origins == original.origins
	}
}

fn Campaign.item_identity_edit(tree &Tree, before &Index) ! {
	source := tree.source
	mut registry := Registry{ file: FileId(0) }
	registry.revise(tree)
	mut parts := source.split('\n')
	first := parts[0]
	parts.delete(0)
	parts << first
	parts.insert(0, 'fn inserted() {}')
	changed := parts.join('\n').replace('value int', 'value i64')
	parsed := EntryPoint.file.source(changed)!
	after := registry.revise(parsed.tree)
	assert before.item(after.id(0)) == none
	for slot in 1 .. after.surface.items.len {
		previous := slot % before.surface.items.len
		assert after.item(before.id(previous)) == none
		expected := before.surface.items[previous].names
		assert after.surface.items[slot].names == expected
	}
}

fn (paths Corpus) items() ! {
	mut total := 0
	for path in paths {
		file := EntryPoint.file.source(os.read_file(path)!)!
		surface := Surface.lower(file.tree)
		model := ItemModel{file.tree}
		model.verify(surface)
		model.identities(surface)!
		total += surface.items.len
		println('file\t${path}\t${surface.items.len}')
	}
	println('files=${paths.len}; items=${total}')
}
