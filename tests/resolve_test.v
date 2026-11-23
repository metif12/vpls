module main

import modules.project { Module }
import modules.hir { Index, Registry }
import modules.parser { EntryPoint }
import modules.resolve { World }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn resolve_index(store &Store, id FileId, mut registry Registry) !&Index {
	view := store.view(id)!
	parsed := EntryPoint.file.source(view.text.content)!
	return registry.revise(parsed.tree)
}

fn test_module_resolution_tracks_visibility_edits_and_preserves_old_worlds() {
	mut store := &Store{}
	source := 'pub fn target() {}'
	library_id := store.open('untitled:lib', 1, source)!
	client_id := store.open('untitled:app', 1, 'import lib { target }')!
	mut library_registry := Registry{ file: library_id }
	mut client_registry := Registry{ file: client_id }
	library := resolve_index(store, library_id, mut library_registry)!
	client := resolve_index(store, client_id, mut client_registry)!
	lib := Module[&hir.Index]{'lib', [library]}
	app := Module[&hir.Index]{'app', [client]}
	before := World.new([lib, app], none)!
	definition := (before.lookup(client_id, 'target') as resolve.Definition)
	span := before.definition(definition.id)?.selection
	assert source[span.start..span.end] == 'target'
	changed := '// 中😀\nfn target() {}'
	store.change('untitled:lib', 2, [Edit{ text: changed }], .utf16)!
	updated := resolve_index(store, library_id, mut library_registry)!
	assert !updated.same_declarations(library)
	replacement := Module[&hir.Index]{'lib', [updated]}
	after := World.new([replacement, app], none)!
	assert after.lookup(client_id, 'target') == resolve.missing_name
	updated_target := after.lookup(library_id, 'target') as resolve.Definition
	assert updated_target.id != definition.id
	assert before.lookup(client_id, 'target') == resolve.Resolution(definition)
	assert before.definition(definition.id)?.selection == span
	assert after.definition(definition.id) == none
	current := (after.lookup(library_id, 'target') as resolve.Definition)
	selected := after.definition(current.id)?.selection
	assert changed[selected.start..selected.end] == 'target'
	store.close('untitled:lib')!
	removed := World.new([app], none)!
	assert removed.definition(definition.id) == none
	assert removed.lookup(client_id, 'target') == resolve.incomplete_scope
	assert before.definition(definition.id)?.selection == span
}

fn test_unloaded_imports_can_be_resolved_without_retaining_a_negative_result() {
	mut store := &Store{}
	source := 'import a.b as api { value }'
	client_id := store.open('untitled:client', 1, source)!
	mut registry := Registry{ file: client_id }
	client := resolve_index(store, client_id, mut registry)!
	app := Module[&hir.Index]{'app', [client]}
	before := World.new([app], none)!
	assert before.lookup(client_id, 'value') == resolve.incomplete_scope
	library_id := store.set_disk('file:///a/b/value.v', 'pub const value = 1')!
	mut library_registry := Registry{ file: library_id }
	library := resolve_index(store, library_id, mut library_registry)!
	input := Module[&hir.Index]{'a.b', [library]}
	after := World.new([app, input], none)!
	result := after.lookup(client_id, 'value')
	assert result != resolve.incomplete_scope
	assert result is resolve.Definition
	qualified := after.qualified(client_id, 'api', 'value')
	assert resolve.Resolution(result) == qualified
	assert before.lookup(client_id, 'value') == resolve.incomplete_scope
}
