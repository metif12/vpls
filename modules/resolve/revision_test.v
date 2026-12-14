module resolve

import modules.project { Module, BuildConfig, Membership, Discovery }
import modules.task { Cancellation, Control }
import modules.hir { Index, Registry }
import modules.testkit.io { Memory }
import modules.parser { EntryPoint }
import modules.vfs { FileId, Store }

fn test_world_reuses_facts_for_body_and_position_changes() {
	content := 'pub struct Row { value int }\n' +
		'fn read[T](x T) T { return x }'
	mut registry := Registry{ file: FileId(1) }
	parsed := EntryPoint.file.source(content)!
	source := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	variants := [
		'// heading\n' + content,
		content.replace('return x', 'mut y := x\nreturn y'),
		content.replace('value int', 'value /* field */ int'),
	]
	for text in variants {
		next := EntryPoint.file.source(text)!
		updated := registry.source(next.tree)!
		inputs := [Module[&hir.Index]{'app', [updated.index]}]
		revised := World.new(inputs, world)!
		refreshed := world.refresh([updated.index])!
		cold := World.new(inputs, none)!
		assert refreshed.modules.data == world.modules.data
		previous := world.facts.members.scopes
		assert refreshed.facts.members.scopes.data == previous.data
		assert revised.scope(FileId(1))?.index == updated.index
		expected := cold.bind_source(updated)!.names
		assert revised.bind_source(updated)!.names == expected
		assert refreshed.bind_source(updated)!.names == expected
		assert refreshed.modules.data == world.modules.data
		assert world.bind_source(source)!.names.len() > 0
	}
}

fn test_world_invalidates_changed_declarations_imports_and_membership() {
	original := 'pub struct Row { value int }\nfn read(x Row) Row { return x }'
	mut registry := Registry{ file: FileId(1) }
	parsed := EntryPoint.file.source(original)!
	source := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	variants := [
		original.replace('pub struct', 'struct'),
		original.replace('value int', 'value string'),
		original.replace('read(x Row)', 'read(x &Row)'),
		original + '\nfn extra() {}',
		'import missing\n' + original,
	]
	for content in variants {
		next := EntryPoint.file.source(content)!
		updated := registry.source(next.tree)!
		inputs := [Module[&hir.Index]{'app', [updated.index]}]
		revised := World.new(inputs, world)!
		cold := World.new(inputs, none)!
		assert revised.modules.data != world.modules.data
		expected := cold.bind_source(updated)!.names
		assert revised.bind_source(updated)!.names == expected
	}
	empty := World.new([Module[&hir.Index]{'app', []}], world)!
	assert empty.file_ids().len == 0
	duplicate := Module[&hir.Index]{'app', [source.index, source.index]}
	if _ := World.new([duplicate], world) {
		assert false
	}
}

fn test_shared_import_scopes_validate_namespace_changes() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	app_parse := EntryPoint.file.source('import lib\nfn f() lib.Item {}')!
	lib_parse := EntryPoint.file.source('pub struct Item {}')!
	app := app_registry.source(app_parse.tree)!
	lib := lib_registry.source(lib_parse.tree)!
	app_module := Module[&hir.Index]{'app', [app.index]}
	lib_module := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_module, lib_module]
	world := World.new(inputs, none)!
	reused := World.new(inputs, world)!
	assert reused.lookup(FileId(1), 'Item', 'lib') is Definition
	renamed := [inputs[0], Module[&hir.Index]{'other', [lib.index]}]
	changed := World.new(renamed, reused)!
	assert changed.lookup(FileId(1), 'Item', 'lib') == incomplete_scope
	assert world.lookup(FileId(1), 'Item', 'lib') is Definition
}

fn test_partial_revision_keeps_siblings_and_rejects_invalid_updates() {
	mut first := Registry{ file: FileId(1) }
	mut second := Registry{ file: FileId(2) }
	mut third := Registry{ file: FileId(3) }
	a := first.source(EntryPoint.file.source('struct A {}')!.tree)!
	b := second.source(EntryPoint.file.source('struct B {}')!.tree)!
	c := third.source(EntryPoint.file.source('struct C {}')!.tree)!
	sources := [a.index, b.index, c.index]
	world := World.new([Module[&hir.Index]{'app', sources}], none)!
	after_a := first.source(EntryPoint.file.source('struct ChangedA {}')!.tree)!
	parsed_b := EntryPoint.file.source('struct ChangedB {}')!
	after_b := second.source(parsed_b.tree)!
	updated := [after_b.index, after_a.index]
	revised := world.refresh(updated)!
	changed_files := [after_a.index, after_b.index, c.index]
	inputs := [Module[&hir.Index]{'app', changed_files}]
	cold := World.new(inputs, none)!
	for name in ['A', 'B', 'C', 'ChangedA', 'ChangedB'] {
		assert revised.lookup(FileId(3), name) == cold.lookup(FileId(3), name)
	}
	assert world.lookup(FileId(1), 'A') is Definition
	assert world.lookup(FileId(1), 'ChangedA') == missing_name
	if _ := world.refresh([after_a.index, after_a.index]) {
		assert false
	}
	mut unknown := Registry{ file: FileId(4) }
	missing := unknown.source(EntryPoint.file.source('struct D {}')!.tree)!
	if _ := world.refresh([missing.index]) {
		assert false
	}
}

fn test_module_revision_preserves_unrelated_scopes_and_rechecks_imports() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	mut other_registry := Registry{ file: FileId(3) }
	app_text := 'import lib\nfn read(value lib.Row) lib.Row { return value }'
	app_parse := EntryPoint.file.source(app_text)!
	lib_parse := EntryPoint.file.source('pub struct Row {}')!
	other_text := 'struct Local {}\nfn keep() Local {}'
	other_parse := EntryPoint.file.source(other_text)!
	app := app_registry.source(app_parse.tree)!
	lib := lib_registry.source(lib_parse.tree)!
	other := other_registry.source(other_parse.tree)!
	inputs := [
		Module[&hir.Index]{'app', [app.index]},
		Module[&hir.Index]{'lib', [lib.index]},
		Module[&hir.Index]{'other', [other.index]},
	]
	world := World.new(inputs, none)!
	retained := world.bind_source(other)!
	updated_parse := EntryPoint.file.source('struct Row {}\nfn added() {}')!
	updated := lib_registry.source(updated_parse.tree)!
	modified := Module[&hir.Index]{'lib', [updated.index]}
	changed := [inputs[2], modified, inputs[0]]
	revised := World.new(changed, world)!
	refreshed := world.refresh([updated.index])!
	cold := World.new(changed, none)!
	assert (revised.bind_source(app)!).names == (cold.bind_source(app)!).names
	assert (refreshed.bind_source(app)!).names == (cold.bind_source(app)!).names
	other_names := cold.bind_source(other)!.names
	assert refreshed.bind_source(other)!.names == other_names
	assert retained.BindingFacts.in_world(refreshed) == none
	assert voidptr(refreshed.symbols(2)?) == voidptr(world.symbols(2)?)
	assert TypeResult.collect(revised, FileId(1)).len == 0
	assert TypeResult.collect(world, FileId(1)).len > 0
	assert voidptr(revised.symbols(0)?) == voidptr(world.symbols(2)?)
	original_types := TypeResult.collect(world, FileId(3))
	assert TypeResult.collect(revised, FileId(3)) == original_types
	removed := [Module[&hir.Index]{'app', []}, changed[1], inputs[2]]
	after_removal := World.new(removed, revised)!
	assert !after_removal.contains(FileId(1))
	assert TypeResult.collect(after_removal, FileId(1)).len == 0
	assert after_removal.symbols(0)?.entries.len == 0
	assert world.lookup(FileId(1), 'read') is Definition
}

fn test_revision_propagates_alias_changes_into_transitive_embeddings() {
	mut app_registry := Registry{ file: FileId(1) }
	mut aliases_registry := Registry{ file: FileId(2) }
	mut base_registry := Registry{ file: FileId(3) }
	app_text := 'import aliases\nstruct Box { aliases.Row }\n' +
		'fn read(box Box) { box.value }'
	alias_text := 'import base\npub type Row = base.First'
	base_text := 'pub struct First { pub: value int }\n' +
		'pub struct Second { pub: value int }'
	app_parse := EntryPoint.file.source(app_text)!
	alias_parse := EntryPoint.file.source(alias_text)!
	base_parse := EntryPoint.file.source(base_text)!
	app := app_registry.source(app_parse.tree)!
	aliases := aliases_registry.source(alias_parse.tree)!
	base := base_registry.source(base_parse.tree)!
	inputs := [
		Module[&hir.Index]{'app', [app.index]},
		Module[&hir.Index]{'aliases', [aliases.index]},
		Module[&hir.Index]{'base', [base.index]},
	]
	world := World.new(inputs, none)!
	point := app_text.index('value')?
	bound := world.bind_source(app)!
	before := bound.definition_at(point)?
	updated_text := alias_text.replace('First', 'Second')
	updated_parse := EntryPoint.file.source(updated_text)!
	updated := aliases_registry.source(updated_parse.tree)!
	modified := Module[&hir.Index]{'aliases', [updated.index]}
	changed := [inputs[0], modified, inputs[2]]
	revised := World.new(changed, world)!
	cold := World.new(changed, none)!
	assert bound.BindingFacts.in_world(revised) == none
	bindings := revised.bind_source(app)!
	cold_bound := cold.bind_source(app)!
	assert bindings.names == cold_bound.names
	after := bindings.definition_at(point)?
	assert after.target.selection.start == base_text.last_index('value')?
	assert before.target.selection.start == base_text.index('value')?
	assert world.bind_source(app)!.definition_at(point)? == before
	before_members := world.facts.members.scopes
	after_members := revised.facts.members.scopes
	assert after_members.any(it.owner.file == FileId(1))
	assert before_members.any(it.owner.file == FileId(1))
}

fn test_resolved_import_retargeting_invalidates_module_inputs() {
	listing := {
		'/app':       ['v.mod', 'main.v', 'left', 'right', 'dep']
		'/app/left':  ['item.v']
		'/app/right': ['item.v']
	}
	contents := {
		'/app/v.mod':        'Module {}'
		'/app/main.v':       'import dep\npub type Alias = dep.Item'
		'/app/left/item.v':  'pub struct Item {}'
		'/app/right/item.v': 'pub struct Item {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	fs.aliases['/app/dep'] = '/app/left'
	config := BuildConfig.from_platform('linux', 'amd64')!
	discovery := Discovery{ fs: &fs, config: config }
	first := discovery.discover(directories: ['/app'])!
	mut store := &Store{}
	membership := Membership.load(mut store, first)!
	mut registries := map[FileId]Registry{}
	inputs := read_module_inputs(store, membership, mut registries)!
	world := World.new(inputs, none)!
	app := store.id('file:///app/main.v')?
	left := store.id('file:///app/left/item.v')?
	original := world.lookup(app, 'Item', 'dep')
	assert (original as Definition).id.owner.file == left
	types := TypeResult.collect(world, app)
	assert types.len == 1
	owner := types[0].owner
	initial := world.alias_type(owner, .resolved)?
	assert initial.nominal()?.owner.file == left
	fs.aliases['/app/dep'] = '/app/right'
	second := discovery.discover(directories: ['/app'])!
	installed := Membership.load(mut store, second)!
	right := store.id('file:///app/right/item.v')?
	changed := read_module_inputs(store, installed, mut registries)!
	revised := World.new(changed, world)!
	cold := World.new(changed, none)!
	expected := cold.lookup(app, 'Item', 'dep')
	actual := revised.lookup(app, 'Item', 'dep')
	assert actual == expected
	assert (actual as Definition).id.owner.file == right
	assert TypeResult.collect(revised, app) != types
	updated := revised.alias_type(owner, .resolved)?
	assert updated.nominal()?.owner.file == right
	assert world.lookup(app, 'Item', 'dep') == original
	reused := revised.refresh([]&hir.Index{})!
	assert reused.modules.data == revised.modules.data
}

fn read_module_inputs(store &Store, membership &Membership,
	mut registries map[FileId]Registry) ![]Module[&hir.Index] {
	mut indexes := map[FileId]&Index{}
	for id, _ in membership.owners {
		view := store.view(id)!
		parsed := EntryPoint.file.source(view.text.content)!
		mut registry := registries[id] or { Registry{ file: id } }
		indexes[id] = registry.revise(parsed.tree)
		registries[id] = registry
	}
	modules := membership.groups[0]
	mut inputs := []Module[&hir.Index]{cap: modules.len}
	for input in modules {
		files := input.files.map(indexes[it] or { panic('missing index') })
		inputs << Module[&hir.Index]{input.path, files}
	}
	return inputs
}

fn test_binding_dependencies_include_missing_imported_names() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	text := 'import lib\nfn read() { lib.missing() }'
	app_parse := EntryPoint.file.source(text)!
	lib_parse := EntryPoint.file.source('module lib')!
	app := app_registry.source(app_parse.tree)!
	lib := lib_registry.source(lib_parse.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	lib_input := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_input, lib_input]
	world := World.new(inputs, none)!
	bound := world.bind_source(app)!
	point := text.index('missing')?
	assert bound.definition_at(point) == none
	next_parse := EntryPoint.file.source('pub fn missing() {}')!
	next := lib_registry.source(next_parse.tree)!
	updated := world.refresh([next.index])!
	assert bound.BindingFacts.in_world(updated) == none
	assert updated.bind_source(app)!.definition_at(point)?
		.target.symbol.owner.file == FileId(2)
	assert bound.definition_at(point) == none
}

fn test_body_recomputation_replaces_namespace_dependency() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	app_parse := EntryPoint.file.source('import lib\nfn read() { lib.item() }')!
	lib_parse := EntryPoint.file.source('pub fn item() {}')!
	app := app_registry.source(app_parse.tree)!
	lib := lib_registry.source(lib_parse.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	lib_input := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_input, lib_input]
	world := World.new(inputs, none)!
	bound := world.bind_source(app)!
	next_parse := EntryPoint.file.source('fn read() { value := 1; value }')!
	next := app_registry.source(next_parse.tree)!
	updated := world.refresh([next.index])!
	bindings := updated.bind_source(next)!
	assert bound.BindingFacts.in_world(updated) == none
	point := next_parse.tree.source.last_index('value')?
	assert bindings.definition_at(point)?.target.symbol.kind == .local
	assert bound.definition_at(app_parse.tree.source.index('item')?) != none
}

fn test_value_queries_validate_module_reads_and_stay_lazy() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	app_parse := EntryPoint.file.source('import lib\nfn make() lib.Row {}')!
	lib_parse := EntryPoint.file.source('pub struct Row {}')!
	app := app_registry.source(app_parse.tree)!
	lib := lib_registry.source(lib_parse.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	lib_input := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_input, lib_input]
	world := World.new(inputs, none)!
	assert world.facts.types.len == 0
	assert world.facts.members.scopes.len == 0
	assert TypeResult.collect(world, FileId(1)).len == 1
	assert world.facts.types.len == 1
	assert world.facts.members.scopes.len == 0
	updated_parse := EntryPoint.file.source('struct Row {}')!
	updated := lib_registry.source(updated_parse.tree)!
	revised := world.refresh([updated.index])!
	assert TypeResult.collect(revised, FileId(1)).len == 0
	assert TypeResult.collect(world, FileId(1)).len == 1
	assert revised.facts.types.values().all(it.alias == unchecked_alias)
	assert revised.facts.members.scopes.len == 0
}

fn test_member_and_alias_queries_restart_lazily_after_declaration_changes() {
	mut app_registry := Registry{ file: FileId(1) }
	mut other_registry := Registry{ file: FileId(2) }
	content := 'struct Row { value int }\ntype Alias = Row\n' +
		'fn f(row Alias) { row.value }'
	app := app_registry.source(EntryPoint.file.source(content)!.tree)!
	other_parse := EntryPoint.file.source('struct Other {}')!
	other := other_registry.source(other_parse.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	other_input := Module[&hir.Index]{'other', [other.index]}
	inputs := [app_input, other_input]
	world := World.new(inputs, none)!
	point := content.last_index('value')?
	before := world.bind_source(app)!.definition_at(point)?
	members := world.facts.members
	assert world.facts.types.len == 1
	assert world.facts.types.values().any(it.alias is &TypeFact)
	assert members.scopes.all(it.owner.file == FileId(1))
	changed := EntryPoint.file.source('struct Changed { field int }')!
	updated := other_registry.source(changed.tree)!
	revised := world.refresh([updated.index])!
	assert revised.facts.members.scopes.len == 0
	assert voidptr(revised.facts.members) != voidptr(members)
	assert revised.bind_source(app)!.definition_at(point)? == before
	assert world.bind_source(app)!.definition_at(point)? == before
}

fn test_member_queries_revalidate_transitive_inputs_for_old_and_new_worlds() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	content := 'import lib\nstruct Box { lib.Row }\n' +
		'fn f(row Box) { row.value }'
	parsed := EntryPoint.file.source(content)!
	app := app_registry.source(parsed.tree)!
	library := 'pub struct Row { pub: value int }'
	before_parse := EntryPoint.file.source(library)!
	lib := lib_registry.source(before_parse.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	lib_input := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_input, lib_input]
	before := World.new(inputs, none)!
	point := content.last_index('value')?
	expected := before.bind_source(app)!.definition_at(point)?
	prior := before.facts.members
	assert prior.scopes.any(it.owner.file == FileId(2))
	changed := EntryPoint.file.source(library.replace('value', 'other'))!
	next := lib_registry.source(changed.tree)!
	after := before.refresh([next.index])!
	assert voidptr(after.facts.members) != voidptr(prior)
	assert after.bind_source(app)!.definition_at(point) == none
	assert before.bind_source(app)!.definition_at(point)? == expected
	assert after.bind_source(app)!.definition_at(point) == none
}

fn test_cancelled_alias_validation_does_not_publish_a_negative_result() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	parsed := EntryPoint.file.source('import lib\npub type Alias = lib.Row')!
	app := app_registry.source(parsed.tree)!
	missing := EntryPoint.file.source('pub struct Other {}')!
	lib := lib_registry.source(missing.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	lib_input := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_input, lib_input]
	before := World.new(inputs, none)!
	name := before.lookup(FileId(1), 'Alias') as Definition
	owner := name.id.owner
	assert before.alias_type(owner, .resolved) == none
	present := EntryPoint.file.source('pub struct Row {}')!
	updated := lib_registry.source(present.tree)!
	after := before.refresh([updated.index])!
	mut token := &Cancellation{}
	token.cancel()
	cancelled := World{ ...after, control: Control{ token: token } }
	assert cancelled.alias_type(owner, .resolved) == none
	assert after.alias_type(owner, .resolved) != none
	assert before.alias_type(owner, .resolved) == none
	assert after.alias_type(owner, .resolved) != none
}

fn test_member_queries_track_method_only_file_membership() {
	mut app_registry := Registry{ file: FileId(1) }
	mut method_registry := Registry{ file: FileId(2) }
	content := 'struct Row {}\nfn f(row Row) { row.extra() }'
	parsed := EntryPoint.file.source(content)!
	app := app_registry.source(parsed.tree)!
	before := World.new([Module[&hir.Index]{'app', [app.index]}], none)!
	point := content.index('extra')?
	assert before.bind_source(app)!.definition_at(point) == none
	method_text := 'fn (row Row) extra() {}'
	method_parse := EntryPoint.file.source(method_text)!
	method := method_registry.source(method_parse.tree)!
	inputs := [Module[&hir.Index]{'app', [app.index, method.index]}]
	after := World.new(inputs, before)!
	assert before.symbols(0)?.methods.len == 0
	assert after.symbols(0)?.methods.len == 1
	resolved := after.bind_source(app)!.definition_at(point)
	assert resolved != none
	found := resolved?
	assert found.target.symbol.owner.file == FileId(2)
	assert found.target.selection.start == method_text.index('extra')?
	assert before.bind_source(app)!.definition_at(point) == none
	assert after.bind_source(app)!.definition_at(point)? == found
}

fn test_repeated_member_queries_share_semantic_generation() {
	uses := []string{len: 128, init: 'row.value'}
	content := 'struct Row { value int }\n' +
		'fn f(row Row) { use(${uses.join(', ')}) }'
	mut registry := Registry{ file: FileId(1) }
	parsed := EntryPoint.file.source(content)!
	source := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	bound := world.bind_source(source)!
	assert world.facts.members.scopes.len == 1
	assert world.facts.types.len == 0
}

fn test_receiver_inference_reads_only_arguments_used_by_the_signature() {
	header := 'struct Row { x int }\nstruct Extra { ignored int }\n' +
		'fn pick[T](row T, extra int) T { return row }\n'
	content := header + 'fn f(row Row, e Extra) { pick(row, e.ignored).x }'
	mut registry := Registry{ file: FileId(1) }
	parsed := EntryPoint.file.source(content)!
	source := registry.source(parsed.tree)!
	world := World.new([Module[&Index]{'app', [source.index]}], none)!
	index := content.last_index('.x')? + 1
	file := world.index_scope(source.index)?
	lookup := file.member_at(&source, index)?
	assert lookup.select('x', .resolve).member != none
	assert world.facts.members.scopes.len == 1
}

fn test_namespace_changes_recheck_missing_import_targets() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	content := 'import lib\npub type Alias = lib.Item\nfn f() { lib.call() }'
	library := 'pub struct Item {}\npub fn call() {}'
	app := app_registry.source(EntryPoint.file.source(content)!.tree)!
	lib := lib_registry.source(EntryPoint.file.source(library)!.tree)!
	app_module := Module[&hir.Index]{'app', [app.index]}
	lib_module := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_module, lib_module]
	before := World.new(inputs, none)!
	bindings := before.bind_source(app)!
	types := TypeResult.collect(before, FileId(1))
	assert types.len == 1
	mut expanded := inputs.clone()
	expanded << Module[&hir.Index]{'zz_unread', []}
	after := World.new(expanded, before)!
	assert bindings.BindingFacts.in_world(after) == none
	assert TypeResult.collect(after, FileId(1)) == types
	missing := World.new([app_module], after)!
	assert bindings.BindingFacts.in_world(missing) == none
	assert TypeResult.collect(missing, FileId(1)).len == 0
	unresolved := missing.bind_source(app)!
	restored := World.new(inputs, missing)!
	assert unresolved.BindingFacts.in_world(restored) == none
	assert TypeResult.collect(restored, FileId(1)) == types
	assert (restored.bind_source(app)!).names == bindings.names
}

fn test_unchanged_binding_positions_keep_their_published_name_sequence() {
	mut registry := Registry{ file: FileId(1) }
	parsed := EntryPoint.file.source('fn work(seed int) int { return seed }')!
	source := registry.source(parsed.tree)!
	mut external := Registry{ file: FileId(2) }
	library := EntryPoint.file.source('fn first() {}')!
	before := external.source(library.tree)!
	app := Module[&hir.Index]{'app', [source.index]}
	other := Module[&hir.Index]{'other', [before.index]}
	world := World.new([app, other], none)!
	bindings := world.bind_source(source)!
	updated := EntryPoint.file.source('fn first() { println(1) }')!
	after := external.source(updated.tree)!
	revision := world.refresh([after.index])!
	reused := bindings.BindingFacts.in_world(revision)?
	assert reused.names == (revision.bind_source(source)!).names
	assert reused.names.values.data == bindings.names.values.data
	assert voidptr(reused.world) == voidptr(revision)
}

fn test_binding_retains_only_the_declaration_generation() {
	mut registry := Registry{ file: FileId(1) }
	content := 'struct Row { value int }\nfn make() Row { return Row{} }\n' +
		'fn use() { row := make()\nconsume(row.value) }'
	parsed := EntryPoint.file.source(content)!
	source := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	bindings := world.bind_source(source)!
	types := TypeResult.collect(world, FileId(1))
	assert voidptr(bindings.declarations) == voidptr(world.facts.declarations)
	assert types.len > 0
}

fn test_type_results_survive_equal_outputs_and_change_with_nominal_targets() {
	mut registry := Registry{ file: FileId(1) }
	content := 'struct Row {}\nstruct Other {}\n' +
		'fn make() Row {}\nfn unrelated() int {}'
	parsed := EntryPoint.file.source(content)!
	source := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	before := TypeResult.collect(world, FileId(1))
	text := content.replace('int {}', 'int { return 1 }')
	updated := registry.source(EntryPoint.file.source(text)!.tree)!
	revised := world.refresh([updated.index])!
	assert source.index.same_declarations(updated.index)
	assert TypeResult.collect(revised, FileId(1)) == before
	changed := text.replace('make() Row', 'make() Other')
	last := registry.source(EntryPoint.file.source(changed)!.tree)!
	after := revised.refresh([last.index])!
	assert TypeResult.collect(after, FileId(1)) != before
	assert TypeResult.collect(world, FileId(1)) == before
}

fn test_module_dependencies_follow_modeled_declaration_changes() {
	mut registry := Registry{ file: FileId(1) }
	before := EntryPoint.file.source('fn first() int { return 1 }')!
	source := registry.source(before.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	read := world.facts.declarations
	parsed := EntryPoint.file.source('fn first() int { return 2 }')!
	changed := registry.source(parsed.tree)!
	revised := world.refresh([changed.index])!
	assert voidptr(read) == voidptr(revised.facts.declarations)
	assert voidptr(revised.symbols(0)?) == voidptr(world.symbols(0)?)
	assert revised.scope(FileId(1))?.index == changed.index
	renamed := EntryPoint.file.source("fn second() string { return 'x' }")!
	new_source := registry.source(renamed.tree)!
	removed := revised.refresh([new_source.index])!
	assert !(voidptr(read) == voidptr(removed.facts.declarations))
	assert world.lookup(FileId(1), 'first') is Definition
	assert removed.lookup(FileId(1), 'first') == missing_name
}

fn test_module_dependencies_include_file_membership() {
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(EntryPoint.file.source('fn first() {}')!.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	read := world.facts.declarations
	mut empty_registry := Registry{ file: FileId(2) }
	empty := empty_registry.source(EntryPoint.file.source('')!.tree)!
	app := Module[&hir.Index]{'app', [empty.index, source.index]}
	prior := Module[&hir.Index]{'aaa', []}
	after := World.new([app, prior], world)!
	assert voidptr(read) != voidptr(after.facts.declarations)
	assert after.lookup(FileId(1), 'first') == world.lookup(FileId(1), 'first')
}

fn test_member_recomputation_keeps_old_definitions_valid() {
	mut registry := Registry{ file: FileId(1) }
	content := 'struct Row { value int }'
	source_parse := EntryPoint.file.source(content)!
	source := registry.source(source_parse.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	before := world.facts.members
	owner := source.index.id(0)
	changed := content.replace('value int', 'value string')
	updated_parse := EntryPoint.file.source(changed)!
	updated := registry.source(updated_parse.tree)!
	revised := world.refresh([updated.index])!
	before_slot := world.member_scope(owner)?
	assert revised.member_scope(owner) == none
	after_slot := revised.member_scope(updated.index.id(0))?
	assert before.scopes[before_slot].names == none
	old := world.scope_names(before_slot)?
	current := revised.scope_names(after_slot)?
	assert current.entries.keys() == old.entries.keys()
	old_value := old.variants[old.entries['value']!]
	old_field := old_value.definition.id.owner
	new_value := current.variants[current.entries['value']!]
	new_field := new_value.definition.id.owner
	assert world.value_type(old_field, none)?.head == TypeHead('int')
	assert revised.value_type(new_field, none)?.head == TypeHead('string')
	renamed := changed.replace('value string', 'other string')
	replaced_parse := EntryPoint.file.source(renamed)!
	replaced := registry.source(replaced_parse.tree)!
	latest := revised.refresh([replaced.index])!
	assert latest.facts.members.scopes != before.scopes
	assert before.scopes[before_slot].names?.variants == old.variants
}

fn test_member_recomputation_includes_embedding_targets() {
	mut registry := Registry{ file: FileId(1) }
	content := 'struct Left { value int }\nstruct Right { value int }\n' +
		'type Pick = Left\nstruct Box { Pick }'
	source_parse := EntryPoint.file.source(content)!
	source := registry.source(source_parse.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	owner := (world.lookup(FileId(1), 'Box') as Definition).id.owner
	before := world.facts.members
	changed := content.replace('= Left', '= Right')
	updated_parse := EntryPoint.file.source(changed)!
	updated := registry.source(updated_parse.tree)!
	revised := world.refresh([updated.index])!
	after := revised.facts.members
	before_slot := world.member_scope(owner)?
	current_owner := (revised.lookup(FileId(1), 'Box') as Definition).id.owner
	after_slot := revised.member_scope(current_owner)?
	assert before.scopes[before_slot].names == none
	old := world.scope_names(before_slot)?
	current := revised.scope_names(after_slot)?
	assert current.variants != old.variants
	assert current.entries.keys() == old.entries.keys()
	after_edge := after.scopes[after_slot].parents?[0]
	before_edge := before.scopes[before_slot].parents?[0]
	old_owner := before.scopes[before_edge.target].owner
	new_owner := after.scopes[after_edge.target].owner
	assert old_owner != new_owner
	assert before.scopes[before_slot].names?.variants == old.variants
}

fn test_alias_misses_track_an_absent_owner_file() {
	mut registry := Registry{ file: FileId(1) }
	text := 'struct Row {}\ntype Alias = Row'
	parsed := EntryPoint.file.source(text)!
	source := registry.source(parsed.tree)!
	inputs := [Module[&hir.Index]{'app', [source.index]}]
	cold := World.new(inputs, none)!
	owner := (cold.lookup(FileId(1), 'Alias') as Definition).id.owner
	before := World.new([]Module[&hir.Index]{}, none)!
	assert before.alias_type(owner, .resolved) == none
	after := World.new(inputs, before)!
	expected := cold.alias_type(owner, .resolved)?
	assert after.alias_type(owner, .resolved)? == expected
	assert before.alias_type(owner, .resolved) == none
	assert after.alias_type(owner, .resolved)? == expected
}

fn test_old_snapshot_queries_do_not_change_declaration_validation() {
	mut app_registry := Registry{ file: FileId(1) }
	mut lib_registry := Registry{ file: FileId(2) }
	content := 'fn target() {}\nfn use() { target() }'
	app := app_registry.source(EntryPoint.file.source(content)!.tree)!
	library := EntryPoint.file.source('fn before() {}')!
	lib := lib_registry.source(library.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	lib_input := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_input, lib_input]
	before := World.new(inputs, none)!
	bindings := before.bind_source(app)!
	changed := EntryPoint.file.source('fn after() {}')!
	updated := lib_registry.source(changed.tree)!
	after := before.refresh([updated.index])!
	assert bindings.BindingFacts.in_world(after) == none
	assert before.lookup(FileId(2), 'before') is Definition
	assert after.lookup(FileId(2), 'before') == missing_name
	assert after.lookup(FileId(2), 'after') is Definition
	assert bindings.BindingFacts.in_world(after) == none
	assert (after.bind_source(app)!).names == bindings.names
	assert (before.bind_source(app)!).names == bindings.names
}

struct TypeResult {
	owner hir.ItemId
	typ   ValueType
}

fn TypeResult.collect(world &World, id FileId) []TypeResult {
	file := world.scope(id) or { return [] }
	mut results := []TypeResult{}
	for slot in 0 .. file.index.surface.items.len {
		owner := file.index.id(slot)
		typ := world.value_type(owner, none) or { continue }
		results << TypeResult{owner, typ}
	}
	results.sort(a.owner < b.owner)
	return results
}

fn test_type_queries_evaluate_only_requested_declarations() {
	mut lines := ['struct Row {}']
	for slot in 0 .. 128 {
		lines << 'fn make_${slot}() Row { return Row{} }'
	}
	mut registry := Registry{ file: FileId(1) }
	parsed := EntryPoint.declarations.source(lines.join('\n'))!
	index := registry.revise(parsed.tree)
	world := World.new([Module[&hir.Index]{'app', [index]}], none)!
	assert world.facts.types.len == 0
	owner := index.id(64)
	first := world.value_type(owner, none)?
	assert world.facts.types.len == 1
	assert world.value_type(owner, none)? == first
	assert world.facts.types.len == 1
	assert world.value_type(index.id(128), none)? == first
	assert world.facts.types.len == 2
}

fn test_binding_facts_share_symbols_while_targets_use_current_positions() {
	mut client := Registry{ file: FileId(1) }
	mut library := Registry{ file: FileId(2) }
	content := 'import lib\nfn use() { lib.make() }'
	declaration := 'pub fn make() {}'
	app := client.source(EntryPoint.file.source(content)!.tree)!
	lib := library.source(EntryPoint.file.source(declaration)!.tree)!
	app_input := Module[&hir.Index]{'app', [app.index]}
	lib_input := Module[&hir.Index]{'lib', [lib.index]}
	inputs := [app_input, lib_input]
	before := World.new(inputs, none)!
	bound := before.bind_source(app)!
	point := content.index('make()')?
	original := bound.definition_at(point)?
	moved := '\n\n' + declaration
	updated := library.source(EntryPoint.file.source(moved)!.tree)!
	after := before.refresh([updated.index])!
	reused := bound.BindingFacts.in_world(after)?
	assert reused.names.values.data == bound.names.values.data
	current := reused.definition_at(point)?
	assert current.target.symbol == original.target.symbol
	assert current.target.selection.start == original.target.selection.start + 2
	assert bound.definition_at(point)? == original
}

fn test_retired_alias_cannot_poison_the_current_ordinal() {
	mut registry := Registry{ file: FileId(1) }
	original := 'pub struct Leaf {}\npub type Alias = Leaf'
	first := registry.revise(EntryPoint.file.source(original)!.tree)
	replaced := original.replace('Leaf', 'Node')
	current := registry.revise(EntryPoint.file.source(replaced)!.tree)
	world := World.new([Module[&Index]{'app', [current]}], none)!
	assert world.alias_type(first.id(1), .declared) == none
	base := world.alias_type(current.id(1), .declared)?
	assert base.nominal()?.owner == current.id(0)
}

fn test_new_embedding_inherits_an_invalid_already_loaded_target() {
	mut base_registry := Registry{ file: FileId(1) }
	mut app_registry := Registry{ file: FileId(2) }
	library := EntryPoint.file.source('pub struct Bad { Missing }')!
	client := EntryPoint.file.source('import lib\nstruct Box { lib.Bad }')!
	base := base_registry.revise(library.tree)
	app := app_registry.revise(client.tree)
	lib := Module[&hir.Index]{'lib', [base]}
	main_module := Module[&hir.Index]{'app', [app]}
	world := World.new([lib, main_module], none)!
	leaf := (world.lookup(FileId(1), 'Bad') as Definition).id.owner
	outer := (world.lookup(FileId(2), 'Box') as Definition).id.owner
	first := world.member_scope(leaf)?
	assert world.facts.members.scopes[first].parents == none
	second := world.member_scope(outer)?
	assert world.facts.members.scopes[second].parents == none
}

fn test_member_lookup_only_materializes_the_selected_receiver() {
	mut registry := Registry{ file: FileId(1) }
	code := 'struct Apple {}\nstruct Pear {}\nfn (a Apple) pick() {}\n' +
		'fn (p Pear) pick() {}'
	parse := EntryPoint.file.source(code)!
	source := registry.source(parse.tree)!
	group := Module[&hir.Index]{'app', [source.index]}
	world := World.new([group], none)!
	apple := (world.lookup(FileId(1), 'Apple') as Definition).id.owner
	pear := (world.lookup(FileId(1), 'Pear') as Definition).id.owner
	first := world.member_scope(apple)?
	assert world.facts.members.scopes.len == 1
	second := world.member_scope(pear)?
	members := world.facts.members
	assert members.scopes[first].names == none
	assert members.scopes[second].names == none
	query := MemberQuery{ kind: .method, name: 'pick' }
	left := world.scope_names(first)?.select(query, world).member?
	assert members.scopes[first].names != none
	assert members.scopes[second].names == none
	right := world.scope_names(second)?.select(query, world).member?
	assert left.id != right.id
}

fn test_name_query_keeps_receiver_dependencies_and_full_bindings() {
	lines := [
		'struct Leaf { value int }',
		'struct Tree { leaf Leaf }',
		'fn root() Tree { return Tree{} }',
		'fn read(value int) int { return root().leaf.value + value }',
	]
	text := lines.join('\n')
	mut registry := Registry{ file: FileId(1) }
	parse := EntryPoint.file.source(text)!
	region := registry.source(parse.tree)!
	group := Module[&hir.Index]{'app', [region.index]}
	world := World.new([group], none)!
	complete := world.bind_source(region)!
	last := text.index('.value +')? + 1
	target := complete.definition_at(last)?.target.symbol
	assert target.kind == .declaration
	mut query := BindingBuffer{}
	sites := query.candidates(world, &region, 'value')!.names
	mut offsets := []int{}
	for site in sites.values {
		if site.id.symbol != target { continue }
		offsets << site.selection.start
	}
	offsets.sort()
	assert offsets == [text.index('value int')?, last]
	local_use := text.last_index('value')?
	assert complete.definition_at(local_use)?.target.symbol != target
}

fn test_receivers_do_not_carry_across_adjacent_bodies() {
	content := 'struct Leaf { value int }\n' +
		'fn root() Leaf { return Leaf{} }\n' +
		'fn good() int { return root().value }\n' +
		'fn bad() int { return unknown().value }'
	mut registry := Registry{ file: FileId(1) }
	tree := EntryPoint.file.source(content)!.tree
	source := registry.source(tree)!
	group := Module[&hir.Index]{'app', [source.index]}
	world := World.new([group], none)!
	bindings := world.bind_source(source)!
	first := content.index('root().value')? + 'root().'.len
	last := content.last_index('.value')? + 1
	assert bindings.definition_at(first) != none
	assert bindings.definition_at(last) == none
}

fn test_cancelled_member_expansion_preserves_published_receivers() {
	code := 'struct Keep {}\nstruct Leaf {}\nstruct Parent { Leaf }'
	mut registry := Registry{ file: FileId(1) }
	index := registry.revise(EntryPoint.file.source(code)!.tree)
	group := Module[&hir.Index]{'app', [index]}
	world := World.new([group], none)!
	keep := (world.lookup(FileId(1), 'Keep') as Definition).id.owner
	parent := (world.lookup(FileId(1), 'Parent') as Definition).id.owner
	assert world.member_scope(keep)? == 0
	mut token := &Cancellation{}
	active := world.with_control(Control{ token: token })
	token.cancel()
	assert active.member_scope(parent) == none
	assert world.facts.members.scopes.len == 1
	assert world.facts.members.slots.len == 1
	assert world.facts.members.scopes[0].parents?.len == 0
	second := world.member_scope(parent)?
	assert world.facts.members.scopes[second].parents?.len == 1
	assert world.member_scope(keep)? == 0
}

struct UnqueriedFile {
	id FileId
}

fn (f UnqueriedFile) file_id() FileId {
	return f.id
}

fn (_ UnqueriedFile) index() &hir.Index {
	panic('module registration read an unqueried declaration index')
}

fn test_world_registration_and_reuse_only_require_file_ids() {
	id := FileId(7)
	modules := [Module[UnqueriedFile]{'app', [UnqueriedFile{id}]}]
	world := World.new(modules, none)!
	assert world.file_ids() == [id]
	reused := World.new(modules, world)!
	assert reused.file_ids(id) == [id]
}

fn test_conditional_aliases_share_a_path_and_follow_entry_edits() {
	selected := [
		'import dep as plain { Pending }',
		'$if x == 2 { import dep as unknown { Pending } }',
	]
	lines := [
		'module main',
		'$if linux {',
		'$if amd64 { import dep as cpu { Item } }',
		'$else { import dep as other { Item } }',
		'import dep as tail',
		'} $else $if windows { import dep as win }',
		'$if custom ? { import dep as custom }',
	]
	main := lines.join('\n')
	dirs := {
		'/app':     ['v.mod', 'main.v', 'dep']
		'/app/dep': ['item.v']
	}
	mut fs := Memory{ directories: dirs }
	fs.contents['/app/v.mod'] = 'Module {}'
	declarations := 'pub struct Item {}\npub struct Pending {}'
	fs.contents['/app/dep/item.v'] = 'module dep\n' + declarations
	config := BuildConfig.from_platform('linux', 'amd64')!
	env := Discovery{ fs: &fs, config: config }
	mut store := &Store{}
	mut registries := map[FileId]Registry{}
	active := ['cpu', 'other']
	for step, arch in ['amd64', 'arm64'] {
		imports := '\n${selected[step]}\n${selected[1 - step]}'
		fs.contents['/app/main.v'] = main.replace('amd64', arch) + imports
		sources := env.discover(directories: ['/app'])!
		membership := Membership.load(mut store, sources)!
		inputs := read_module_inputs(store, membership, mut registries)!
		world := World.new(inputs, none)!
		file := store.id('file:///app/main.v')?
		item := world.lookup(file, 'Item', 'plain')
		assert item is Definition
		assert world.lookup(file, 'Item', 'tail') == Resolution(item)
		assert world.lookup(file, 'Item', active[step]) == Resolution(item)
		assert world.lookup(file, 'Item') == Resolution(item)
		assert world.lookup(file, 'Pending') == incomplete_scope
		inactive := [active[1 - step], 'win', 'custom']
		assert inactive.all(world.lookup(file, 'Item', it) == missing_name)
		assert world.lookup(file, 'Item', 'unknown') == incomplete_scope
	}
}
