module resolve

import modules.hir { Registry, FileSource }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.testkit.semantic { assert_bindings }
import modules.vfs { FileId }

fn source_types(file int, text string) FileSource {
	parsed := Parse.file(Lexed.new(text)) or { panic(err) }
	mut registry := Registry.new(FileId(file))
	return registry.source(parsed.tree) or { panic(err) }
}

fn test_file_type_binding_inherits_the_selected_declaration_environment() {
	text := 'struct T {}\nstruct Box[T] {\n value T\n' +
		' callback fn(T) T\n nested struct { value T }\n}\n' +
		'interface Service[T] { call[T](value T) T }\n' +
		'fn (box Box[T]) apply[T](value T) T {}\n' +
		'type Alias = T'
	source := source_types(1, text)
	world := World.new([ModuleInput{'app', [source.index]}])!
	queries := {
		'value T\n':     'Box'
		'fn(T)':         'Box'
		'value T }':     'Box'
		'value T) T':    'call'
		'Box[T])':       'apply'
		'value T) T {}': 'apply'
		'= T':           'T'
	}
	for anchor, expected in queries {
		start := text.index(anchor)?
		offset := start + anchor.index('T')?
		bound := world.bind_at(source, offset)?
		fragment := source.at(offset)?
		context := TypeContext.from(source.index, fragment.owner)!
		manual := world.bind_types(context, fragment.references)
		assert_bindings(bound, manual)
		link := bound.definition_at(offset)?
		target := source.index.item(link.target.symbol.owner)?
		assert target.names[0] == expected
	}
	assert world.bind_at(source, text.index('value')?) == none
}

fn test_file_type_binding_rejects_mixed_snapshots_and_incomplete_contexts() {
	text := 'struct Item {}\nfn f(value Item) {}'
	source := source_types(1, text)
	same_text := source_types(1, text)
	world := World.new([ModuleInput{'app', [source.index]}])!
	offset := text.last_index('Item')?
	assert world.bind_at(source, offset) != none
	assert world.bind_at(same_text, offset) == none
	absent := source_types(2, text)
	assert world.bind_at(absent, offset) == none
	assert world.bind_at(source, min_int) == none
	assert world.bind_at(source, max_int) == none
	for parameters in ['T,, U', 'T, T', 'int'] {
		broken := 'fn f[${parameters}](value T) {}'
		invalid := source_types(3, broken)
		invalid_world := World.new([ModuleInput{'app', [invalid.index]}])!
		point := broken.last_index('T')?
		assert invalid.at(point) != none
		assert invalid_world.bind_at(invalid, point) == none
	}
}

fn test_file_type_binding_preserves_visibility_and_uncertain_targets() {
	library := source_types(1, 'pub struct Item {}\nstruct Hidden {}')
	text := 'import lib as api\n' +
		'fn f[T](a api.Item, b api.Hidden, c C.FILE, d T.Member) Unknown {}'
	source := source_types(2, text)
	inputs := [
		ModuleInput{'lib', [library.index]},
		ModuleInput{'app', [source.index]},
	]
	world := World.new(inputs)!
	offset := text.index('Item')?
	bound := world.bind_at(source, offset)?
	link := bound.definition_at(offset)?
	assert link.target.symbol.owner == library.index.ids[0]
	for name in ['Hidden', 'FILE', 'Member', 'Unknown'] {
		point := text.index(name)?
		bindings := world.bind_at(source, point)?
		assert bindings.definition_at(point) == none
	}
}
