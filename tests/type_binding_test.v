module main

import modules.project { Module }
import modules.hir { Region, Registry }
import modules.parser { EntryPoint }
import modules.resolve { TypeContext, World }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn binding_source(store &Store, file FileId, mut registry Registry) !Region {
	view := store.view(file)!
	parsed := EntryPoint.file.source(view.text.content)!
	return registry.source(parsed.tree)
}

fn test_type_bindings_follow_visibility_and_preserve_old_targets() {
	mut store := &Store{}
	lib_uri := 'untitled:lib'
	lib_id := store.open(lib_uri, 1, 'pub struct Item {}')!
	content := 'import lib as api\nfn f[T](value map[T][]api.Item) {}'
	app_id := store.open('untitled:app', 1, content)!
	mut lr := Registry{ file: lib_id }
	mut ar := Registry{ file: app_id }
	library := binding_source(store, lib_id, mut lr)!
	client := binding_source(store, app_id, mut ar)!
	lib := Module[&hir.Index]{'lib', [library.index]}
	app := Module[&hir.Index]{'app', [client.index]}
	world := World.new([lib, app], none)!
	before := world.bind_source(client)!
	point := content.index('Item')?
	target := before.definition_at(point)?.target
	first := before.names.at(0)
	mut copied := [first]
	for slot in 1 .. before.names.len() {
		copied << before.names.at(slot)
	}
	copied.reverse_in_place()
	assert copied[0] != first
	assert before.names.at(0) == first
	store.change(lib_uri, 2, [Edit{ text: '// 中😀\nstruct Item {}' }], .utf16)!
	updated := binding_source(store, lib_id, mut lr)!
	assert !updated.index.same_declarations(library.index)
	replacement := Module[&hir.Index]{'lib', [updated.index]}
	after_world := World.new([replacement, app], world)!
	after := after_world.bind_source(client)!
	assert after.definition_at(point) == none
	assert before.definition_at(point)?.target == target
	store.close(lib_uri)!
	removed := World.new([app], world)!
	assert removed.bind_source(client)!.definition_at(point) == none
}

fn test_generic_edits_replace_the_environment_without_mutating_old_bindings() {
	mut store := &Store{}
	uri := 'untitled:generics'
	content := 'struct T {}\nstruct Box[T] { value T }'
	id := store.open(uri, 1, content)!
	mut registry := Registry{ file: id }
	before := binding_source(store, id, mut registry)!
	world := World.new([Module[&hir.Index]{'app', [before.index]}], none)!
	bound := world.bind_source(before)!
	point := content.last_index('T')?
	original := bound.definition_at(point)?
	assert original.target.symbol.kind == .parameter
	changed := '// 中😀\n' + content.replace('Box[T]', 'Box[U]')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	after := binding_source(store, id, mut registry)!
	assert !after.index.same_declarations(before.index)
	updated := World.new([Module[&hir.Index]{'app', [after.index]}], world)!
	current := updated.bind_source(after)!
	link := current.definition_at(changed.last_index('T')?)?
	assert link.target.symbol.kind == .declaration
	assert link.target.symbol.owner == after.index.id(0)
	assert bound.definition_at(point)? == original
	assert (world.bind_source(before)!).names == bound.names
}

fn test_repairing_generics_and_signature_types_retries_missing_links() {
	mut store := &Store{}
	uri := 'untitled:generic-repair'
	content := 'fn f[T,, U](value U) T {}'
	id := store.open(uri, 1, content)!
	mut registry := Registry{ file: id }
	before := binding_source(store, id, mut registry)!
	if _ := TypeContext.from(before.index, before.index.id(0)) {
		assert false
	}
	world := World.new([Module[&hir.Index]{'app', [before.index]}], none)!
	bound := world.bind_source(before)!
	assert bound.definition_at(content.index('value U')? + 6) == none
	fixed := content.replace('T,, U', 'T, U')
	store.change(uri, 2, [Edit{ text: fixed }], .utf16)!
	after := binding_source(store, id, mut registry)!
	assert !after.index.same_declarations(before.index)
	updated := World.new([Module[&hir.Index]{'app', [after.index]}], world)!
	resolved := updated.bind_source(after)!
	link := resolved.definition_at(fixed.index('value U')? + 6)?
	span := link.target.selection
	assert fixed[span.start..span.end] == 'U'
	assert link.target.symbol.kind == .parameter
	assert bound.definition_at(content.index('value U')? + 6) == none
}

fn test_loading_the_prelude_retries_unresolved_type_names() {
	mut store := &Store{}
	content := 'type Callback = fn(IError) int'
	id := store.open('untitled:main', 1, content)!
	mut ar := Registry{ file: id }
	client := binding_source(store, id, mut ar)!
	app := Module[&hir.Index]{'app', [client.index]}
	world := World.new([app], none)!
	before := world.bind_source(client)!
	point := content.index('IError')?
	assert before.definition_at(point) == none
	builtin_source := 'pub interface IError {}'
	file := store.set_disk('file:///builtin/error.v', builtin_source)!
	mut br := Registry{ file: file }
	prelude := binding_source(store, file, mut br)!
	builtin := Module[&hir.Index]{'builtin', [prelude.index]}
	after := World.new([app, builtin], world)!
	bound := after.bind_source(client)!
	assert bound.definition_at(point)?.target.symbol.owner.file == file
	assert before.definition_at(point) == none
}

fn test_method_receiver_parameters_and_return_types_rebind_together() {
	mut store := &Store{}
	uri := 'untitled:method-types'
	content := 'struct Box[T] {}\n' +
		'fn (b Box[T]) apply[T](left, right T, flag bool) (T, Box[T]) {}'
	id := store.open(uri, 1, content)!
	mut registry := Registry{ file: id }
	before := binding_source(store, id, mut registry)!
	world := World.new([Module[&hir.Index]{'app', [before.index]}], none)!
	bound := world.bind_source(before)!
	method := before.index.id(before.index.surface.items.len - 1)
	for fragment in before.fragments {
		if fragment.owner != method { continue }
		for site in fragment.references.sites.filter(it.id == 'T') {
			span := site.selection
			target := bound.definition_at(span.start)?.target
			assert target.symbol.owner == method
		}
	}
	changed := '// 中😀\n' + content
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	after := binding_source(store, id, mut registry)!
	updated := World.new([Module[&hir.Index]{'app', [after.index]}], world)!
	current := updated.bind_source(after)!
	old_point := content.last_index('T')?
	new_point := changed.last_index('T')?
	assert bound.definition_at(old_point)?.target.symbol.owner == method
	assert current.definition_at(new_point)?.target.symbol.owner == method
	assert bound.definition_at(old_point) != current.definition_at(new_point)
}

fn test_utf16_type_name_repairs_preserve_old_links() {
	mut store := &Store{}
	uri := 'untitled:type-repair'
	content := '// 😀\nstruct Item {}\nfn f(value Item) {}'
	id := store.open(uri, 1, content)!
	mut registry := Registry{ file: id }
	before := binding_source(store, id, mut registry)!
	world := World.new([Module[&hir.Index]{'app', [before.index]}], none)!
	bound := world.bind_source(before)!
	point := content.last_index('Item')?
	original := bound.definition_at(point)?
	broken := content[..point] + 'api.' + content[point + 4..]
	store.change(uri, 2, [Edit{ text: broken }], .utf16)!
	invalid := binding_source(store, id, mut registry)!
	missing := World.new([Module[&hir.Index]{'app', [invalid.index]}], world)!
	assert missing.bind_source(invalid)!.definition_at(point) == none
	fixed := '// 中😀\n' + content
	store.change(uri, 3, [Edit{ text: fixed }], .utf16)!
	after := binding_source(store, id, mut registry)!
	updated := World.new([Module[&hir.Index]{'app', [after.index]}], world)!
	repaired_point := fixed.last_index('Item')?
	position := store.view(id)!.text.position(repaired_point, .utf16)!
	offset := store.view(id)!.text.offset(position, .utf16)!
	current := updated.bind_source(after)!.definition_at(offset)?
	assert current.target.symbol.owner == after.index.id(0)
	assert updated.definition(original.target.symbol) == none
	assert current.target.selection.start == fixed.index('Item')?
	assert original.target.selection.start == content.index('Item')?
	assert current.source.start != original.source.start
	assert bound.definition_at(point)? == original
}
