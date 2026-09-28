module main

import modules.ast
import modules.hir { Index, Registry, Surface, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeContext, World }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn binding_index(store &Store, file FileId, mut registry Registry) !&Index {
	view := store.view(file)!
	parsed := Parse.file(Lexed.new(view.text.content))!
	return registry.update(Surface.lower(parsed.tree))
}

fn binding_refs(store &Store, file FileId) !TypeRefs {
	view := store.view(file)!
	parsed := Parse.file(Lexed.new(view.text.content))!
	for node in parsed.tree.walk() {
		if typ := ast.TypeRef.cast(node) {
			return TypeRefs.lower(typ)
		}
	}
	return error('input has no type root')
}

fn test_type_bindings_follow_visibility_edits_and_keep_old_targets() {
	mut store := Store.new()
	lib_uri := 'untitled:lib'
	lib_id := store.open(lib_uri, 1, 'pub struct Item {}')!
	app_source := 'import lib as api\nfn f[T](value map[T][]api.Item) {}'
	app_id := store.open('untitled:app', 1, app_source)!
	mut lib_registry := Registry.new(lib_id)
	mut app_registry := Registry.new(app_id)
	library := binding_index(store, lib_id, mut lib_registry)!
	client := binding_index(store, app_id, mut app_registry)!
	lib := ModuleInput{'lib', [library]}
	app := ModuleInput{'app', [client]}
	world := World.new([lib, app])!
	context := TypeContext.new(app_id, ['T'])!
	before := world.bind_types(context, binding_refs(store, app_id)!)
	target := before.names[0].target.candidates[0].id
	span := world.selection(target)?
	assert before.names[0].target.status == .bound
	changed := '// 中😀\nstruct Item {}'
	store.change(lib_uri, 2, [Edit{ text: changed }], .utf16)!
	updated := binding_index(store, lib_id, mut lib_registry)!
	assert updated.ids == library.ids
	replacement := ModuleInput{'lib', [updated]}
	after_world := World.new([replacement, app])!
	after := after_world.bind_types(context, before.references)
	assert after.names[0].target.status == .missing
	assert after.names[0].target.candidates.len == 0
	assert before.names[0].target.status == .bound
	assert world.selection(target)? == span
	assert after_world.selection(target)? != span
	store.close(lib_uri)!
	removed_world := World.new([app])!
	removed := removed_world.bind_types(context, before.references)
	assert removed.names[0].target.status == .incomplete
	assert before.context.parameter(before.parameters[0].target) == 'T'
}

fn test_loading_prelude_retries_unresolved_types_in_a_new_world() {
	mut store := Store.new()
	app_source := 'type Callback = fn(IError) int'
	app_id := store.open('untitled:main', 1, app_source)!
	mut app_registry := Registry.new(app_id)
	client := binding_index(store, app_id, mut app_registry)!
	app := ModuleInput{'app', [client]}
	world := World.new([app])!
	context := TypeContext.new(app_id, [])!
	refs := binding_refs(store, app_id)!
	before := world.bind_types(context, refs)
	assert before.names[0].target.status == .incomplete
	uri := 'file:///builtin/error.v'
	file := store.set_disk(uri, 'pub interface IError { msg() string }')!
	mut registry := Registry.new(file)
	prelude := binding_index(store, file, mut registry)!
	input := ModuleInput{'builtin', [prelude]}
	updated := World.new([app, input])!
	after := updated.bind_types(context, refs)
	assert after.names[0].target.status == .bound
	assert after.names[0].target.candidates[0].id.item.file == file
	assert before.names[0].target.status == .incomplete
	assert before.builtins == after.builtins
}

fn test_repairing_a_type_name_updates_its_binding_and_source_map() {
	mut store := Store.new()
	uri := 'untitled:repair'
	source := 'import lib as api\nfn f(value api.) {}'
	app_id := store.open(uri, 1, source)!
	lib_id := store.set_disk('file:///lib/item.v', 'pub struct Item {}')!
	mut app_registry := Registry.new(app_id)
	mut lib_registry := Registry.new(lib_id)
	app := binding_index(store, app_id, mut app_registry)!
	lib := binding_index(store, lib_id, mut lib_registry)!
	library := ModuleInput{'lib', [lib]}
	input := ModuleInput{'app', [app]}
	world := World.new([input, library])!
	context := TypeContext.new(app_id, [])!
	before := world.bind_types(context, binding_refs(store, app_id)!)
	assert before.names[0].target.status == .invalid
	assert before.deferred.len == 1
	old_span := before.references.origin(before.names[0].reference)
	changed := '// 中😀\n' + source.replace('api.', 'api.Item')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	updated := binding_index(store, app_id, mut app_registry)!
	assert updated.ids.last() == app.ids.last()
	replacement := ModuleInput{'app', [updated]}
	after_world := World.new([replacement, library])!
	after := after_world.bind_types(context, binding_refs(store, app_id)!)
	assert after.names[0].target.status == .bound
	assert after.deferred.len == 0
	span := after.references.origin(after.names[0].reference)
	assert changed[span.start..span.end].trim_space() == 'api.Item'
	assert span != old_span
	assert before.references.origin(before.names[0].reference) == old_span
	assert before.references.get(before.names[0].reference).text == 'api.'
}
