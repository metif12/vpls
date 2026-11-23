module resolve

import modules.project { Module }
import modules.hir { Registry, Region }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn source_types(file int, text string) Region {
	parsed := EntryPoint.file.source(text) or { panic(err) }
	mut registry := Registry{ file: FileId(file) }
	return registry.source(parsed.tree) or { panic(err) }
}

fn test_file_type_binding_inherits_the_selected_declaration_environment() {
	text := 'struct T {}\nstruct Box[T] {\n value T\n' +
		' callback fn(T) T\n nested struct { value T }\n}\n' +
		'interface Service[T] { call[T](value T) T }\n' +
		'fn (box Box[T]) apply[T](value T) T {}\n' +
		'type Alias = T'
	source := source_types(1, text)
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	queries := {
		'value T\n':     'Box'
		'fn(T)':         'Box'
		'value T }':     'Box'
		'value T) T':    'call'
		'Box[T])':       'apply'
		'value T) T {}': 'apply'
		'= T':           'T'
	}
	bound := world.bind_source(source)!
	for anchor, expected in queries {
		start := text.index(anchor)?
		offset := start + anchor.index('T')?
		link := bound.definition_at(offset)?
		target := source.index.item(link.target.symbol.owner)?
		assert target.names[0] == expected
	}
}

fn test_file_type_binding_rejects_mixed_snapshots_and_incomplete_contexts() {
	text := 'struct Item {}\nfn f(value Item) {}'
	source := source_types(1, text)
	same_text := source_types(1, text)
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	offset := text.last_index('Item')?
	bound := world.bind_source(source)!
	assert bound.definition_at(offset) != none
	if _ := world.bind_source(same_text) {
		assert false
	}
	absent := source_types(2, text)
	if _ := world.bind_source(absent) {
		assert false
	}
	assert bound.definition_at(min_int) == none
	assert bound.definition_at(max_int) == none
	for parameters in ['T,, U', 'T, T', 'int'] {
		broken := 'fn f[${parameters}](value T) {}'
		invalid := source_types(3, broken)
		invalid_module := Module[&hir.Index]{'app', [invalid.index]}
		invalid_world := World.new([invalid_module], none)!
		point := broken.last_index('T')?
		bindings := invalid_world.bind_source(invalid)!
		assert bindings.definition_at(point) == none
	}
}

fn test_file_type_binding_preserves_visibility_and_uncertain_targets() {
	library := source_types(1, 'pub struct Item {}\nstruct Hidden {}')
	text := 'import lib as api\n' +
		'fn f[T](a api.Item, b api.Hidden, c C.FILE, d T.Member) Unknown {}'
	source := source_types(2, text)
	inputs := [
		Module[&hir.Index]{'lib', [library.index]},
		Module[&hir.Index]{'app', [source.index]},
	]
	world := World.new(inputs, none)!
	offset := text.index('Item')?
	bound := world.bind_source(source)!
	link := bound.definition_at(offset)?
	assert link.target.symbol.owner == library.index.id(0)
	for name in ['Hidden', 'FILE', 'Member', 'Unknown'] {
		point := text.index(name)?
		assert bound.definition_at(point) == none
	}
}

fn test_invalid_outer_parameters_are_not_hidden_by_inner_shadowing() {
	text := 'interface Outer[T, T] { apply[T](value T) T }'
	source := source_types(1, text)
	world := World.new([Module[&hir.Index]{'app', [source.index]}], none)!
	bound := world.bind_source(source)!
	for anchor in ['T, T', 'T] {', 'T](value', 'T) T', 'T }'] {
		point := text.index(anchor)?
		assert bound.definition_at(point) == none
	}
}

fn test_empty_bindings_track_invalid_generic_context_changes() {
	before := 'interface _[T, T] { _(value T) T }'
	after := 'interface _[T] { _(value T) T }'
	mut registry := Registry{ file: FileId(1) }
	first := EntryPoint.file.source(before)!
	previous := registry.source(first.tree)!
	world := World.new([Module[&hir.Index]{'app', [previous.index]}], none)!
	bound := world.bind_source(previous)!
	assert bound.names.len() == 0
	parsed := EntryPoint.file.source(after)!
	index := registry.revise(parsed.tree)
	current := index.lower(parsed.tree.root())!
	updated := world.refresh([index])!
	actual := bound.BindingFacts.in_world(updated) or {
		updated.bind_source(current)!
	}
	expected := updated.bind_source(current)!
	assert actual.names == expected.names
	point := after.last_index('T')?
	link := actual.definition_at(point)?
	assert link.target.symbol.kind == .parameter
}
