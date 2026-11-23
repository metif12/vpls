module main

import modules.project { Module }
import modules.hir { Registry, Region }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn file_types(store &Store, file FileId, mut registry Registry) !Region {
	view := store.view(file)!
	parsed := EntryPoint.file.source(view.text.content)!
	return registry.source(parsed.tree)
}

fn test_file_type_selection_tracks_edits_and_keeps_old_snapshot_links() {
	mut store := &Store{}
	uri := 'untitled:type-source'
	content := 'struct Item {}\nstruct Box[T] { value T }\n' +
		'fn f(value Item) {}'
	file := store.open(uri, 1, content)!
	mut registry := Registry{ file: file }
	before := file_types(store, file, mut registry)!
	world := World.new([Module[&hir.Index]{'app', [before.index]}], none)!
	offset := content.last_index('Item')?
	bound := world.bind_source(before)!
	link := bound.definition_at(offset)?
	changed := '// 中😀\n' + content.replace('value T', 'value []Item')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	after := file_types(store, file, mut registry)!
	assert !before.index.same_declarations(after.index)
	updated := World.new([Module[&hir.Index]{'app', [after.index]}], none)!
	if _ := updated.bind_source(before) {
		assert false
	}
	if _ := world.bind_source(after) {
		assert false
	}
	point := changed.index('[]Item')? + 2
	snapshot := store.view(file)!.text
	position := snapshot.position(point, .utf16)!
	current := snapshot.offset(position, .utf16)!
	bindings := updated.bind_source(after)!
	new_link := bindings.definition_at(current)?
	assert new_link.target.symbol.owner == after.index.id(0)
	assert new_link.target.symbol.owner != link.target.symbol.owner
	assert new_link.target.selection != link.target.selection
	broken := changed.replace('[]Item', 'api.')
	store.change(uri, 3, [Edit{ text: broken }], .utf16)!
	recovered := file_types(store, file, mut registry)!
	assert !recovered.index.same_declarations(before.index)
	module_input := Module[&hir.Index]{'app', [recovered.index]}
	recovery := World.new([module_input], updated)!
	missing := recovery.bind_source(recovered)!
	assert missing.definition_at(broken.index('api.')?) == none
	store.close(uri)!
	assert world.bind_source(before)!.definition_at(offset)? == link
	assert updated.bind_source(after)!.definition_at(current)? == new_link
}

fn test_body_only_edits_leave_file_type_fragments_equal() {
	mut store := &Store{}
	uri := 'untitled:type-body'
	content := 'struct Item {}\nfn f[T](value T) Item { return Item{} }'
	file := store.open(uri, 1, content)!
	mut registry := Registry{ file: file }
	before := file_types(store, file, mut registry)!
	fragments := before.fragments
	changed := content.replace('return Item{}', 'broken := fn(')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	after := file_types(store, file, mut registry)!
	assert after.index.same_declarations(before.index)
	assert after.index.surface.items == before.index.surface.items
	assert after.fragments == fragments
}
