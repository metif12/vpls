module main

import modules.hir { Index, Registry, Surface }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, World }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn resolve_index(store &Store, id FileId, mut registry Registry) !&Index {
	view := store.view(id)!
	parsed := Parse.file(Lexed.new(view.text.content))!
	return registry.update(Surface.lower(parsed.tree))
}

fn test_module_resolution_tracks_visibility_edits_and_preserves_old_worlds() {
	mut store := Store.new()
	source := 'pub fn target() {}'
	library_id := store.open('untitled:lib', 1, source)!
	client_id := store.open('untitled:app', 1, 'import lib { target }')!
	mut library_registry := Registry.new(library_id)
	mut client_registry := Registry.new(client_id)
	library := resolve_index(store, library_id, mut library_registry)!
	client := resolve_index(store, client_id, mut client_registry)!
	lib := ModuleInput{'lib', [library]}
	app := ModuleInput{'app', [client]}
	before := World.new([lib, app])!
	definition := before.lookup(client_id, 'target').definitions[0]
	span := before.declaration(definition.id)?.selection
	assert source[span.start..span.end] == 'target'
	changed := '// 中😀\nfn target() {}'
	store.change('untitled:lib', 2, [Edit{ text: changed }], .utf16)!
	updated := resolve_index(store, library_id, mut library_registry)!
	assert updated.ids == library.ids
	replacement := ModuleInput{'lib', [updated]}
	after := World.new([replacement, app])!
	assert after.lookup(client_id, 'target').definitions.len == 0
	assert after.lookup(library_id, 'target').definitions[0].id == definition.id
	assert before.lookup(client_id, 'target').definitions == [definition]
	assert before.declaration(definition.id)?.selection == span
	assert after.declaration(definition.id)?.selection != span
	store.close('untitled:lib')!
	removed := World.new([app])!
	assert removed.declaration(definition.id) == none
	assert !removed.lookup(client_id, 'target').complete
	assert before.declaration(definition.id)?.selection == span
}

fn test_unloaded_imports_can_be_resolved_without_retaining_a_negative_result() {
	mut store := Store.new()
	source := 'import a.b as api { value }'
	client_id := store.open('untitled:client', 1, source)!
	mut registry := Registry.new(client_id)
	client := resolve_index(store, client_id, mut registry)!
	app := ModuleInput{'app', [client]}
	before := World.new([app])!
	assert !before.lookup(client_id, 'value').complete
	library_id := store.set_disk('file:///a/b/value.v', 'pub const value = 1')!
	mut library_registry := Registry.new(library_id)
	library := resolve_index(store, library_id, mut library_registry)!
	input := ModuleInput{'a.b', [library]}
	after := World.new([app, input])!
	result := after.lookup(client_id, 'value')
	assert result.complete
	assert result.definitions.len == 1
	assert result == after.qualified(client_id, 'api', 'value')
	assert !before.lookup(client_id, 'value').complete
	assert before.lookup(client_id, 'value').definitions.len == 0
}
