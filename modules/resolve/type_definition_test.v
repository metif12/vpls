module resolve

import modules.project { Module }
import modules.hir { Registry }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn test_type_definition_rejects_foreign_source_snapshot() {
	content := 'struct Row {}\nfn f(row Row) { use(row) }'
	parsed := EntryPoint.file.source(content)!
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	bindings := world.bind_source(source)!
	link := bindings.definition_at(content.last_index('row')?)?
	typ := bindings.local_type(link.target)?
	assert typ.selection.start == content.index('Row')?
	updated := EntryPoint.file.source('// shift\n' + content)!
	changed := registry.source(updated.tree)!
	if _ := world.bind_source(changed) {
		assert false, 'foreign snapshot'
	}
	local := source.local(link.target.symbol)?
	assert local.source.local(local.id).name == 'row'
	assert source.local(typ.symbol) == none
}

fn test_type_definition_follows_cross_module_return_types_and_aliases() {
	content := 'import lib\nfn f() { value := lib.make()\nuse(value) }'
	library := 'struct Hidden {}\npub type Alias = Hidden\n' +
		'pub fn make() Alias { return Alias{} }'
	mut app := Registry{ file: FileId(1) }
	mut lib := Registry{ file: FileId(2) }
	parsed := EntryPoint.file.source(content)!
	dependency := EntryPoint.file.source(library)!
	source := app.source(parsed.tree)!
	external := lib.source(dependency.tree)!
	inputs := [
		Module[&hir.Index]{'app', [source.index]},
		Module[&hir.Index]{'lib', [external.index]},
	]
	world := World.new(inputs, none)!
	bindings := world.bind_source(source)!
	link := bindings.definition_at(content.last_index('value')?)?
	typ := bindings.local_type(link.target)?
	assert typ.symbol.owner.file == FileId(2)
	assert typ.selection.start == library.index('Alias')?
}

fn test_external_type_navigation_uses_declarations_without_external_bodies() {
	content := 'import lib\nfn f(x lib.Box) { x.item\nlib.Color.red\nx }'
	library := 'pub struct Item {}\npub struct Box { pub: item Item }\n' +
		'pub enum Color { red }\npub type Alias = Item\npub fn make() Item {}'
	mut app := Registry{ file: FileId(1) }
	mut lib := Registry{ file: FileId(2) }
	parsed := EntryPoint.file.source(content)!
	dependency := EntryPoint.file.source(library)!
	source := app.source(parsed.tree)!
	index := lib.revise(dependency.tree)
	app_input := Module[&hir.Index]{'app', [source.index]}
	lib_input := Module[&hir.Index]{'lib', [index]}
	inputs := [app_input, lib_input]
	world := World.new(inputs, none)!
	bindings := world.bind_source(source)!
	expected := {
		'Box)':   'Box {'
		'item\n': 'Item {}'
		'red\n':  'Color {'
		'x }':    'Box {'
	}
	for query, declaration in expected {
		point := content.index(query)?
		link := bindings.definition_at(point)?
		typ := if link.target.symbol.kind == .local {
			bindings.local_type(link.target)?
		} else {
			world.declared_type_target(link.target)?
		}
		assert typ.symbol.owner.file == index.file
		assert typ.selection.start == library.index(declaration)?
	}
}

fn test_type_definition_evaluates_deep_local_dependency_chains() {
	mut lines := ['struct Row {}', 'fn f(input Row) {']
	for slot in 0 .. 1000 {
		previous := if slot == 0 { 'input' } else { 'local${slot - 1}' }
		lines << 'local${slot} := ${previous}'
	}
	lines << 'use(local999) }'
	content := lines.join('\n')
	parsed := EntryPoint.file.source(content)!
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	inputs := [Module[&hir.Index]{'app', [source.index]}]
	world := World.new(inputs, none)!
	bindings := world.bind_source(source)!
	link := bindings.definition_at(content.last_index('local999')?)?
	typ := bindings.local_type(link.target)?
	assert typ.selection.start == content.index('Row')?
}
