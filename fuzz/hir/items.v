module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.hir { Index, Registry, Surface }
import modules.testkit.semantic { ItemModel }
import modules.vfs { FileId }
import rand

fn Campaign.declaration_items() ! {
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
	file := Parse.file(Lexed.new(source))!
	surface := Surface.lower(file.tree)
	assert surface.items.len == expected.len
	for slot, item in surface.items {
		assert item.names == [expected[slot]]
		assert item.parent == -1
	}
	model := ItemModel{file.tree}
	model.verify(surface)
	before := model.identities(surface)!
	Campaign.item_identity_edit(source, before)!
	mut registry := Registry.new(FileId(0))
	retained := registry.update(surface)!
	changed := '// 中😀\n' + source.replace('call(value)', 'other(value, 1)')
	updated := Parse.file(Lexed.new(changed))!
	after := registry.update(Surface.lower(updated.tree))!
	assert before.surface.items == after.surface.items
	assert before.ids == after.ids
	assert retained.surface.items.data == after.surface.items.data
	assert retained.ids.data == after.ids.data
	assert retained.surface.origins == surface.origins
	mutated := Campaign.mutate(source.bytes())!.bytestr()
	recovered := Parse.file(Lexed.new(mutated))!
	recovery := ItemModel{recovered.tree}
	recovery.verify(Surface.lower(recovered.tree))
	recovery.identities(Surface.lower(recovered.tree))!
}

fn Campaign.item_identity_edit(source string, before &Index) ! {
	mut registry := Registry.new(FileId(0))
	registry.update(before.surface)!
	mut parts := source.split('\n')
	first := parts[0]
	parts.delete(0)
	parts << first
	parts.insert(0, 'fn inserted() {}')
	changed := parts.join('\n').replace('value int', 'value i64')
	parsed := Parse.file(Lexed.new(changed))!
	after := registry.update(Surface.lower(parsed.tree))!
	assert after.ids[0] !in before.ids
	for slot in 1 .. after.ids.len {
		previous := slot % before.ids.len
		assert after.ids[slot] == before.ids[previous]
	}
}
