module resolve

import modules.hir { Index, Registry }
import modules.project { BuildConfig, Membership, Search, WorkspaceSet }
import modules.testkit.io { Memory }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.vfs { FileId, Store }

fn test_world_reuses_facts_for_body_and_position_changes() {
	content := 'pub struct Row { value int }\n' +
		'fn read[T](x T) T { return x }'
	mut registry := Registry.new(FileId(1))
	parsed := Parse.file(Lexed.new(content))!
	source := registry.source(parsed.tree)!
	world := World.new([ModuleInput{'app', [source.index]}])!
	variants := [
		'// heading\n' + content,
		content.replace('return x', 'mut y := x\nreturn y'),
		content.replace('value int', 'value /* field */ int'),
	]
	for text in variants {
		next := Parse.file(Lexed.new(text))!
		updated := registry.source(next.tree)!
		inputs := [ModuleInput{'app', [updated.index]}]
		revised := world.revise(inputs)!
		cold := World.new(inputs)!
		assert revised.modules.data == world.modules.data
		assert revised.members.scopes.data == world.members.scopes.data
		assert revised.files[FileId(1)]!.index == updated.index
		assert revised.bind_source(updated)! == cold.bind_source(updated)!
		assert world.bind_source(source)!.names.len() > 0
	}
}

fn test_world_invalidates_changed_declarations_imports_and_membership() {
	original := 'pub struct Row { value int }\nfn read(x Row) Row { return x }'
	mut registry := Registry.new(FileId(1))
	parsed := Parse.file(Lexed.new(original))!
	source := registry.source(parsed.tree)!
	world := World.new([ModuleInput{'app', [source.index]}])!
	variants := [
		original.replace('pub struct', 'struct'),
		original.replace('value int', 'value string'),
		original.replace('read(x Row)', 'read(x &Row)'),
		original + '\nfn extra() {}',
		'import missing\n' + original,
	]
	for content in variants {
		next := Parse.file(Lexed.new(content))!
		updated := registry.source(next.tree)!
		inputs := [ModuleInput{'app', [updated.index]}]
		revised := world.revise(inputs)!
		cold := World.new(inputs)!
		assert revised.modules.data != world.modules.data
		assert revised.bind_source(updated)! == cold.bind_source(updated)!
	}
	empty := world.revise([ModuleInput{'app', []}])!
	assert empty.files.len == 0
	if _ := world.revise([ModuleInput{'app', [source.index, source.index]}]) {
		assert false
	}
}

fn test_shared_import_scopes_validate_namespace_changes() {
	mut app_registry := Registry.new(FileId(1))
	mut lib_registry := Registry.new(FileId(2))
	app_parse := Parse.file(Lexed.new('import lib\nfn f() lib.Item {}'))!
	lib_parse := Parse.file(Lexed.new('pub struct Item {}'))!
	app := app_registry.source(app_parse.tree)!
	lib := lib_registry.source(lib_parse.tree)!
	app_module := ModuleInput{'app', [app.index]}
	lib_module := ModuleInput{'lib', [lib.index]}
	inputs := [app_module, lib_module]
	world := World.new(inputs)!
	original := world.modules[0].imports
	assert voidptr(original) == voidptr(world.modules[1].imports)
	reused := world.revise(inputs)!
	assert voidptr(reused.modules[0].imports) == voidptr(original)
	assert reused.qualified(FileId(1), 'lib', 'Item').definitions.len == 1
	renamed := [inputs[0], ModuleInput{'other', [lib.index]}]
	changed := reused.revise(renamed)!
	assert voidptr(changed.modules[0].imports) != voidptr(original)
	assert changed.qualified(FileId(1), 'lib', 'Item').definitions.len == 0
	assert world.qualified(FileId(1), 'lib', 'Item').definitions.len == 1
}

fn test_module_revision_preserves_unrelated_scopes_and_rechecks_imports() {
	mut app_registry := Registry.new(FileId(1))
	mut lib_registry := Registry.new(FileId(2))
	mut other_registry := Registry.new(FileId(3))
	app_text := 'import lib\nfn read(value lib.Row) lib.Row { return value }'
	app_parse := Parse.file(Lexed.new(app_text))!
	lib_parse := Parse.file(Lexed.new('pub struct Row {}'))!
	other_text := 'struct Local {}\nfn keep() Local {}'
	other_parse := Parse.file(Lexed.new(other_text))!
	app := app_registry.source(app_parse.tree)!
	lib := lib_registry.source(lib_parse.tree)!
	other := other_registry.source(other_parse.tree)!
	inputs := [
		ModuleInput{'app', [app.index]},
		ModuleInput{'lib', [lib.index]},
		ModuleInput{'other', [other.index]},
	]
	world := World.new(inputs)!
	updated_parse := Parse.file(Lexed.new('struct Row {}\nfn added() {}'))!
	updated := lib_registry.source(updated_parse.tree)!
	changed := [inputs[0], ModuleInput{'lib', [updated.index]}, inputs[2]]
	revised := world.revise(changed)!
	cold := World.new(changed)!
	assert revised.bind_source(app)! == cold.bind_source(app)!
	assert revised.files[FileId(1)]!.types.facts.len == 0
	assert world.files[FileId(1)]!.types.facts.len > 0
	stable := world.modules[2].symbols.definitions
	assert revised.modules[2].symbols.definitions.data == stable.data
	original_types := world.files[FileId(3)]!.types.facts
	assert revised.files[FileId(3)]!.types.facts.data == original_types.data
	removed := [ModuleInput{'app', []}, changed[1], inputs[2]]
	after_removal := revised.revise(removed)!
	assert FileId(1) !in after_removal.files
	assert after_removal.modules[0].symbols.definitions.len == 0
	assert world.lookup(FileId(1), 'read').definitions.len == 1
}

fn test_revision_propagates_alias_changes_into_transitive_embeddings() {
	mut app_registry := Registry.new(FileId(1))
	mut aliases_registry := Registry.new(FileId(2))
	mut base_registry := Registry.new(FileId(3))
	app_text := 'import aliases\nstruct Box { aliases.Row }\n' +
		'fn read(box Box) { box.value }'
	alias_text := 'import base\npub type Row = base.First'
	base_text := 'pub struct First { pub: value int }\n' +
		'pub struct Second { pub: value int }'
	app_parse := Parse.file(Lexed.new(app_text))!
	alias_parse := Parse.file(Lexed.new(alias_text))!
	base_parse := Parse.file(Lexed.new(base_text))!
	app := app_registry.source(app_parse.tree)!
	aliases := aliases_registry.source(alias_parse.tree)!
	base := base_registry.source(base_parse.tree)!
	inputs := [
		ModuleInput{'app', [app.index]},
		ModuleInput{'aliases', [aliases.index]},
		ModuleInput{'base', [base.index]},
	]
	world := World.new(inputs)!
	point := app_text.index('value')?
	before := world.bind_source(app)!.definition_at(point)?
	updated_text := alias_text.replace('First', 'Second')
	updated_parse := Parse.file(Lexed.new(updated_text))!
	updated := aliases_registry.source(updated_parse.tree)!
	changed := [inputs[0], ModuleInput{'aliases', [updated.index]}, inputs[2]]
	revised := world.revise(changed)!
	cold := World.new(changed)!
	bindings := revised.bind_source(app)!
	assert bindings == cold.bind_source(app)!
	after := bindings.definition_at(point)?
	assert after.target.selection.start == base_text.last_index('value')?
	assert before.target.selection.start == base_text.index('value')?
	assert world.bind_source(app)!.definition_at(point)? == before
	assert revised.members.scopes.len == world.members.scopes.len
}

fn test_resolved_import_retargeting_invalidates_module_inputs() {
	listing := {
		'/app':       ['v.mod', 'main.v', 'left', 'right', 'dep']
		'/app/left':  ['item.v']
		'/app/right': ['item.v']
	}
	contents := {
		'/app/v.mod':        'Module {}'
		'/app/main.v':       'import dep\nfn read(value dep.Item) {}'
		'/app/left/item.v':  'pub struct Item {}'
		'/app/right/item.v': 'pub struct Item {}'
	}
	mut fs := Memory{ directories: listing, contents: contents }
	fs.aliases['/app/dep'] = '/app/left'
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(fs, '/app', [])!
	first := search.capture(fs, config, '/app')!
	mut store := Store.new()
	initial := WorkspaceSet.new(first)!
	membership := initial.install(mut store, project.empty_membership)!
	inputs := ModuleInput.read(store, membership)!
	world := World.new(inputs)!
	app := store.id('file:///app/main.v')?
	left := store.id('file:///app/left/item.v')?
	right := store.id('file:///app/right/item.v')?
	original := world.qualified(app, 'dep', 'Item')
	assert original.definitions[0].id.item.file == left
	fs.aliases['/app/dep'] = '/app/right'
	second := search.capture(fs, config, '/app')!
	replacement := WorkspaceSet.new(second)!
	installed := replacement.install(mut store, membership)!
	changed := ModuleInput.read(store, installed)!
	revised := world.revise(changed)!
	cold := World.new(changed)!
	expected := cold.qualified(app, 'dep', 'Item')
	actual := revised.qualified(app, 'dep', 'Item')
	assert actual == expected
	assert actual.definitions[0].id.item.file == right
	assert world.qualified(app, 'dep', 'Item') == original
	reused := revised.revise(changed)!
	assert reused.modules.data == revised.modules.data
}

fn ModuleInput.read(store &Store, membership &Membership) ![]ModuleInput {
	mut indexes := map[FileId]&Index{}
	for id, _ in membership.owners {
		view := store.view(id)!
		parsed := Parse.file(Lexed.new(view.text.content))!
		mut registry := Registry.new(id)
		source := registry.source(parsed.tree)!
		indexes[id] = source.index
	}
	mut inputs := []ModuleInput{cap: membership.modules.len}
	for input in membership.modules {
		files := input.files.map(indexes[it] or { panic('missing index') })
		inputs << ModuleInput{input.path, files}
	}
	return inputs
}
