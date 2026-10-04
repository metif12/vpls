module main

import modules.hir { Registry, FileSource }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, World }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn file_types(store &Store, file FileId, mut registry Registry) !FileSource {
	view := store.view(file)!
	parsed := Parse.file(Lexed.new(view.text.content))!
	return registry.source(parsed.tree)
}

fn test_file_type_selection_tracks_edits_and_keeps_old_snapshot_links() {
	mut store := Store.new()
	uri := 'untitled:type-source'
	content := 'struct Item {}\nstruct Box[T] { value T }\n' +
		'fn f(value Item) {}'
	file := store.open(uri, 1, content)!
	mut registry := Registry.new(file)
	before := file_types(store, file, mut registry)!
	world := World.new([ModuleInput{'app', [before.index]}])!
	offset := content.last_index('Item')?
	bound := world.bind_at(before, offset)?
	link := bound.definition_at(offset)?
	changed := '// 中😀\n' + content.replace('value T', 'value []Item')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	after := file_types(store, file, mut registry)!
	assert before.index.ids == after.index.ids
	updated := World.new([ModuleInput{'app', [after.index]}])!
	assert updated.bind_at(before, offset) == none
	assert world.bind_at(after, offset) == none
	point := changed.index('[]Item')? + 2
	snapshot := store.view(file)!.text
	position := snapshot.position(point, .utf16)!
	current := snapshot.offset(position, .utf16)!
	bindings := updated.bind_at(after, current)?
	new_link := bindings.definition_at(current)?
	assert new_link.target.symbol.owner == link.target.symbol.owner
	assert new_link.target.selection != link.target.selection
	broken := changed.replace('[]Item', 'api.')
	store.change(uri, 3, [Edit{ text: broken }], .utf16)!
	recovered := file_types(store, file, mut registry)!
	assert recovered.index.ids == before.index.ids
	assert recovered.at(broken.index('api.')?) == none
	store.close(uri)!
	assert world.bind_at(before, offset)?.definition_at(offset)? == link
	assert updated.bind_at(after, current)?.definition_at(current)? == new_link
}

fn test_body_only_edits_leave_file_type_fragments_equal() {
	mut store := Store.new()
	uri := 'untitled:type-body'
	content := 'struct Item {}\nfn f[T](value T) Item { return Item{} }'
	file := store.open(uri, 1, content)!
	mut registry := Registry.new(file)
	before := file_types(store, file, mut registry)!
	offset := content.index(') Item')? + 2
	fragment := before.at(offset)?
	changed := content.replace('return Item{}', 'broken := fn(')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	after := file_types(store, file, mut registry)!
	assert after.index.ids == before.index.ids
	assert after.index.surface.items == before.index.surface.items
	assert after.at(offset)? == fragment
	assert after.at(changed.index('broken')?) == none
}
