module resolve

import modules.hir { Registry }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.vfs { FileId }

fn test_type_definition_rejects_foreign_source_snapshot() {
	content := 'struct Row {}\nfn f(row Row) { use(row) }'
	parsed := Parse.file(Lexed.new(content))!
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree)!
	world := World.new([ModuleInput{'app', [source.index]}])!
	bindings := world.bind_source(source)!
	link := bindings.definition_at(content.last_index('row')?)?
	typ := world.type_definition(source, link)?
	assert typ.target.selection.start == content.index('Row')?
	updated := Parse.file(Lexed.new('// shift\n' + content))!
	changed := registry.source(updated.tree)!
	assert world.type_definition(changed, link) == none
	local := source.local(link.target.symbol)?
	assert local.source.body.local(local.id).name == 'row'
	assert source.local(typ.target.symbol) == none
}

fn test_type_definition_follows_cross_module_return_types_and_aliases() {
	content := 'import lib\nfn f() { value := lib.make()\nuse(value) }'
	library := 'struct Hidden {}\npub type Alias = Hidden\n' +
		'pub fn make() Alias { return Alias{} }'
	mut app := Registry.new(FileId(1))
	mut lib := Registry.new(FileId(2))
	parsed := Parse.file(Lexed.new(content))!
	dependency := Parse.file(Lexed.new(library))!
	source := app.source(parsed.tree)!
	external := lib.source(dependency.tree)!
	inputs := [
		ModuleInput{'app', [source.index]},
		ModuleInput{'lib', [external.index]},
	]
	world := World.new(inputs)!
	bindings := world.bind_source(source)!
	link := bindings.definition_at(content.last_index('value')?)?
	typ := world.type_definition(source, link)?
	assert typ.target.symbol.owner.file == FileId(2)
	assert typ.target.selection.start == library.index('Alias')?
}
