module main

import modules.ast
import modules.hir { Index, ParameterList, Registry, Surface, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.resolve { ModuleInput, TypeContext, World }
import modules.testkit.semantic { assert_bindings, assert_entries }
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
	context := TypeContext.from(client, client.ids.last())!
	before := world.bind_types(context, binding_refs(store, app_id)!)
	target := before.names[0].target.candidates[0].id
	span := world.declaration(target)?.selection
	assert before.names[0].target.status() == .bound
	changed := '// 中😀\nstruct Item {}'
	store.change(lib_uri, 2, [Edit{ text: changed }], .utf16)!
	updated := binding_index(store, lib_id, mut lib_registry)!
	assert updated.ids == library.ids
	replacement := ModuleInput{'lib', [updated]}
	after_world := World.new([replacement, app])!
	after := after_world.bind_types(context, before.references)
	assert after.names[0].target.status() == .missing
	assert after.names[0].target.candidates.len() == 0
	assert before.names[0].target.status() == .bound
	assert world.declaration(target)?.selection == span
	assert after_world.declaration(target)?.selection != span
	store.close(lib_uri)!
	removed_world := World.new([app])!
	removed := removed_world.bind_types(context, before.references)
	assert removed.names[0].target.status() == .incomplete
	assert before.context.parameter(before.parameters[0].target).name == 'T'
}

fn test_generic_edits_update_environments_and_keep_old_parameter_targets() {
	mut store := Store.new()
	uri := 'untitled:generics'
	source := 'struct T {}\nstruct Box[T] { value T }'
	file := store.open(uri, 1, source)!
	mut registry := Registry.new(file)
	before := binding_index(store, file, mut registry)!
	before_names := before.surface.items[2].parameters as ParameterList
	assert before_names.len() == 1
	owner := before.ids.last()
	context := TypeContext.from(before, owner)!
	world := World.new([ModuleInput{'app', [before]}])!
	refs := binding_refs(store, file)!
	bound := world.bind_types(context, refs)
	parameter := bound.parameters[0].target
	origin := context.parameter(parameter).origin?
	assert source[origin.range.start..origin.range.end] == 'T'
	changed := '// 中😀\n' + source.replace('Box[T]', 'Box[U]')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	after := binding_index(store, file, mut registry)!
	assert after.ids == before.ids
	after_names := after.surface.items[2].parameters as ParameterList
	assert after_names.get(0) == 'U'
	assert before_names.get(0) == 'T'
	updated := TypeContext.from(after, owner)!
	after_world := World.new([ModuleInput{'app', [after]}])!
	rebound := after_world.bind_types(updated, binding_refs(store, file)!)
	assert rebound.parameters.len() == 0
	assert rebound.names[0].target.status() == .bound
	resolved := rebound.names[0].target.definition()?
	assert resolved.item == before.ids[0]
	retained := bound.context.parameter(parameter)
	assert retained.name == 'T'
	assert retained.origin? == origin
	assert_bindings(world.bind_types(context, refs), bound)
}

fn test_repairing_generic_syntax_enables_item_context_construction() {
	mut store := Store.new()
	uri := 'untitled:generic-repair'
	source := 'fn f[T,, U](value U) T {}'
	file := store.open(uri, 1, source)!
	mut registry := Registry.new(file)
	before := binding_index(store, file, mut registry)!
	mut rejected := false
	TypeContext.from(before, before.ids[0]) or {
		assert err.msg() == 'incomplete generic parameter list'
		rejected = true
	}
	assert rejected
	repaired := source.replace('T,, U', 'T, U')
	store.change(uri, 2, [Edit{ text: repaired }], .utf16)!
	after := binding_index(store, file, mut registry)!
	assert before.ids == after.ids
	context := TypeContext.from(after, before.ids[0])!
	world := World.new([ModuleInput{'app', [after]}])!
	bindings := world.bind_types(context, binding_refs(store, file)!)
	assert bindings.parameters.len() == 1
	id := bindings.parameters[0].target
	parameter := context.parameter(id)
	assert parameter.name == 'U'
	span := parameter.origin?.range
	assert repaired[span.start..span.end] == 'U'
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
	assert before.names[0].target.status() == .incomplete
	uri := 'file:///builtin/error.v'
	file := store.set_disk(uri, 'pub interface IError { msg() string }')!
	mut registry := Registry.new(file)
	prelude := binding_index(store, file, mut registry)!
	input := ModuleInput{'builtin', [prelude]}
	updated := World.new([app, input])!
	after := updated.bind_types(context, refs)
	assert after.names[0].target.status() == .bound
	assert after.names[0].target.candidates[0].id.item.file == file
	assert before.names[0].target.status() == .incomplete
	assert_entries(before.builtins, after.builtins)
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
	assert before.names[0].target.status() == .invalid
	assert before.deferred.len() == 1
	old_span := before.references.origin(before.names[0].reference)
	changed := '// 中😀\n' + source.replace('api.', 'api.Item')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	updated := binding_index(store, app_id, mut app_registry)!
	assert updated.ids.last() == app.ids.last()
	replacement := ModuleInput{'app', [updated]}
	after_world := World.new([replacement, library])!
	after := after_world.bind_types(context, binding_refs(store, app_id)!)
	assert after.names[0].target.status() == .bound
	assert after.deferred.len() == 0
	span := after.references.origin(after.names[0].reference)
	assert changed[span.start..span.end].trim_space() == 'api.Item'
	assert span != old_span
	assert before.references.origin(before.names[0].reference) == old_span
	assert before.references.get(before.names[0].reference).text == 'api.'
}

fn binding_signature(store &Store, file FileId) !TypeRefs {
	view := store.view(file)!
	parsed := Parse.file(Lexed.new(view.text.content))!
	for node in parsed.tree.walk() {
		function := ast.Function.cast(node) or { continue }
		return TypeRefs.lower(function)
	}
	return error('input has no function signature')
}

fn test_full_method_signatures_bind_in_the_declaration_environment() {
	mut store := Store.new()
	lib_source := 'pub struct Item {}\npub struct Other {}'
	lib_id := store.set_disk('file:///lib/types.v', lib_source)!
	uri := 'untitled:method'
	source := 'import lib as api\nstruct Box[T] {}\n' +
		'fn (mut box Box[T]) apply[T](left, right T, flag bool) !api.Item {' +
		' hidden := fn(value BodyOnly) OtherBody { return OtherBody{} } }'
	file := store.open(uri, 1, source)!
	mut app_registry := Registry.new(file)
	mut lib_registry := Registry.new(lib_id)
	app := binding_index(store, file, mut app_registry)!
	lib := binding_index(store, lib_id, mut lib_registry)!
	world := World.new([ModuleInput{'app', [app]}, ModuleInput{'lib', [lib]}])!
	owner := app.ids.last()
	context := TypeContext.from(app, owner)!
	refs := binding_signature(store, file)!
	before := world.bind_types(context, refs)
	assert before.names.len() == 2
	for binding in before.names.iter() {
		assert binding.target.status() == .bound
	}
	assert before.builtins.len() == 1
	assert before.parameters.len() == 2
	assert before.deferred.len() == 0
	for parameter in before.parameters.iter() {
		assert context.parameter(parameter.target).origin?.symbol.owner == owner
	}
	body_edit := source.replace('return OtherBody{}', 'broken := fn(')
	store.change(uri, 2, [Edit{ text: body_edit }], .utf16)!
	assert binding_signature(store, file)! == refs
	changed := '// 中😀\n' + source.replace('!api.Item', '?api.Other')
	store.change(uri, 3, [Edit{ text: changed }], .utf16)!
	updated := binding_index(store, file, mut app_registry)!
	assert updated.ids == app.ids
	after_refs := binding_signature(store, file)!
	replacement := ModuleInput{'app', [updated]}
	after_world := World.new([replacement, ModuleInput{'lib', [lib]}])!
	after_context := TypeContext.from(updated, owner)!
	after := after_world.bind_types(after_context, after_refs)
	old_result := before.names[before.names.len() - 1]
	assert old_result.target.candidates[0].id.name == 'Item'
	new_result := after.names[after.names.len() - 1]
	assert new_result.target.candidates[0].id.name == 'Other'
	span := after.references.origin(new_result.reference)
	assert changed[span.start..span.end].trim_space() == 'api.Other'
	store.close(uri)!
	assert_bindings(before, world.bind_types(context, refs))
}

fn test_full_signature_repair_preserves_slots_and_rebinds_missing_types() {
	mut store := Store.new()
	uri := 'untitled:signature-repair'
	file := store.open(uri, 1, 'fn f(left, right')!
	mut registry := Registry.new(file)
	index := binding_index(store, file, mut registry)!
	world := World.new([ModuleInput{'app', [index]}])!
	context := TypeContext.from(index, index.ids[0])!
	before := world.bind_types(context, binding_signature(store, file)!)
	assert before.deferred.len() == 2
	assert before.builtins.len() == 0
	repaired := 'fn f(left, right int) !bool { return true }'
	store.change(uri, 2, [Edit{ text: repaired }], .utf16)!
	updated := binding_index(store, file, mut registry)!
	assert updated.ids == index.ids
	after_world := World.new([ModuleInput{'app', [updated]}])!
	after_context := TypeContext.from(updated, updated.ids[0])!
	after_refs := binding_signature(store, file)!
	after := after_world.bind_types(after_context, after_refs)
	assert after.deferred.len() == 0
	assert after.builtins.len() == 2
	assert before.deferred.len() == 2
}

fn test_type_definition_targets_retain_their_bound_world_after_edits() {
	mut store := Store.new()
	lib_uri := 'untitled:navigation-lib'
	app_uri := 'untitled:navigation-app'
	lib_source := 'pub struct Item {}'
	app_source := 'import lib as api\nfn f[T](value T) api.Item {}'
	lib_file := store.open(lib_uri, 1, lib_source)!
	app_file := store.open(app_uri, 1, app_source)!
	mut lib_registry := Registry.new(lib_file)
	mut app_registry := Registry.new(app_file)
	lib := binding_index(store, lib_file, mut lib_registry)!
	app := binding_index(store, app_file, mut app_registry)!
	world := World.new([ModuleInput{'app', [app]}, ModuleInput{'lib', [lib]}])!
	context := TypeContext.from(app, app.ids.last())!
	before := world.bind_types(context, binding_signature(store, app_file)!)
	item := before.names[0].reference
	parameter := before.parameters[0].reference
	item_target := before.target(item)?
	parameter_target := before.target(parameter)?
	assert item_target.symbol.owner.file == lib_file
	assert parameter_target.symbol.owner == app.ids.last()
	lib_changed := '// 中😀\n' + lib_source
	app_changed := '// 中😀\n' + app_source.replace('[T]', '[U]')
	store.change(lib_uri, 2, [Edit{ text: lib_changed }], .utf16)!
	store.change(app_uri, 2, [Edit{ text: app_changed }], .utf16)!
	updated_lib := binding_index(store, lib_file, mut lib_registry)!
	updated_app := binding_index(store, app_file, mut app_registry)!
	inputs := [
		ModuleInput{'app', [updated_app]},
		ModuleInput{'lib', [updated_lib]},
	]
	current_world := World.new(inputs)!
	current_context := TypeContext.from(updated_app, app.ids.last())!
	current_refs := binding_signature(store, app_file)!
	after := current_world.bind_types(current_context, current_refs)
	assert after.parameters.len() == 0
	assert after.target(after.names[0].reference) == none
	new_reference := after.names[1].reference
	new_item := after.target(new_reference)?
	assert new_item.symbol.owner == item_target.symbol.owner
	assert new_item.selection != item_target.selection
	span := new_item.selection
	assert lib_changed[span.start..span.end] == 'Item'
	without_lib := World.new([ModuleInput{'app', [updated_app]}])!
	unavailable := without_lib.bind_types(current_context, current_refs)
	assert unavailable.target(unavailable.names[1].reference) == none
	store.close(lib_uri)!
	store.close(app_uri)!
	assert before.target(item)? == item_target
	assert before.target(parameter)? == parameter_target
	old_span := before.references.origin(item)
	assert old_span != after.references.origin(new_reference)
}

fn test_type_position_navigation_tracks_utf16_edits_and_repairs() {
	mut store := Store.new()
	lib_source := 'pub struct Item {}'
	lib_id := store.set_disk('file:///lib/item.v', lib_source)!
	uri := 'untitled:type-position'
	source := 'import lib as api\nfn f[T](x T, v api. /* 中😀 */ Item) {}'
	file := store.open(uri, 1, source)!
	mut lib_registry := Registry.new(lib_id)
	mut app_registry := Registry.new(file)
	library := binding_index(store, lib_id, mut lib_registry)!
	app := binding_index(store, file, mut app_registry)!
	lib := ModuleInput{'lib', [library]}
	world := World.new([lib, ModuleInput{'app', [app]}])!
	context := TypeContext.from(app, app.ids.last())!
	refs := binding_signature(store, file)!
	before := world.bind_types(context, refs)
	offset := source.index('Item')?
	snapshot := store.view(file)!.text
	position := snapshot.position(offset, .utf16)!
	point := snapshot.offset(position, .utf16)!
	link := before.definition_at(point)?
	assert link.source.start == offset
	assert link.target.symbol.owner == library.ids[0]
	assert snapshot.content == source
	broken := '// 中😀\n' + source.replace('Item', '')
	store.change(uri, 2, [Edit{ text: broken }], .utf16)!
	recovering := binding_index(store, file, mut app_registry)!
	assert recovering.ids == app.ids
	broken_world := World.new([lib, ModuleInput{'app', [recovering]}])!
	broken_context := TypeContext.from(recovering, recovering.ids.last())!
	broken_refs := binding_signature(store, file)!
	missing := broken_world.bind_types(broken_context, broken_refs)
	assert missing.definition_at(broken.index('api. /*')?) == none
	repaired := broken.replace('/* 中😀 */ ', '/* 中😀 */ @Item')
	store.change(uri, 3, [Edit{ text: repaired }], .utf16)!
	updated := binding_index(store, file, mut app_registry)!
	assert updated.ids == app.ids
	after_world := World.new([lib, ModuleInput{'app', [updated]}])!
	after_context := TypeContext.from(updated, updated.ids.last())!
	after_refs := binding_signature(store, file)!
	after := after_world.bind_types(after_context, after_refs)
	current := store.view(file)!.text
	new_offset := repaired.index('@Item')?
	new_position := current.position(new_offset, .utf16)!
	new_point := current.offset(new_position, .utf16)!
	new_link := after.definition_at(new_point)?
	assert new_link.source != link.source
	assert new_link.target == link.target
	store.close(uri)!
	assert before.definition_at(point)? == link
	assert after.definition_at(new_point)? == new_link
}
