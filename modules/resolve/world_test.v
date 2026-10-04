module resolve

import modules.hir { Index, Registry, Surface }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.vfs { FileId }

fn indexed(file int, source string) &Index {
	parsed := Parse.file(Lexed.new(source)) or { panic(err) }
	assert parsed.diagnostics.len == 0, source
	mut registry := Registry.new(FileId(file))
	return registry.update(Surface.lower(parsed.tree)) or { panic(err) }
}

fn test_modules_share_private_declarations_but_imports_are_file_local() {
	library := indexed(1, 'module lib\npub fn visible() {}\nfn hidden() {}')
	source := 'module app\nimport lib as api { visible }\nfn local() {}'
	first := indexed(2, source)
	second := indexed(3, 'module app\nfn another() {}')
	lib := ModuleInput{'lib', [library]}
	app := ModuleInput{'app', [second, first]}
	world := World.new([lib, app])!
	assert world.lookup(FileId(3), 'local').definitions[0].id.item.file == 2
	assert world.lookup(FileId(2), 'visible').definitions[0].id.item.file == 1
	assert world.lookup(FileId(3), 'visible').definitions.len == 0
	assert world.qualified(FileId(2), 'api', 'visible').definitions.len == 1
	assert world.qualified(FileId(2), 'lib', 'visible').definitions.len == 0
	assert world.qualified(FileId(3), 'api', 'visible').definitions.len == 0
	assert world.qualified(FileId(2), 'api', 'hidden').definitions.len == 0
	assert world.lookup(FileId(1), 'hidden').definitions.len == 1
}

fn test_module_bindings_exclude_methods_members_and_foreign_names() {
	source := 'pub struct Item { field int }\n' +
		'pub enum State { ready }\n' +
		'pub interface Reader { read() }\n' +
		'pub type Alias = int\n' +
		'pub const limit = 1\n' +
		'pub __global ( count int )\n' +
		'fn (i Item) method() {}\nfn C.foreign()\nfn Item.static() {}'
	index := indexed(1, source)
	input := ModuleInput{'app', [index]}
	world := World.new([input])!
	for name in ['Item', 'State', 'Reader', 'Alias', 'limit', 'count'] {
		result := world.lookup(FileId(1), name)
		assert result.complete
		assert result.definitions.len == 1
		assert result.definitions[0].modifiers.has(.exported)
		span := world.declaration(result.definitions[0].id)?.selection
		assert source[span.start..span.end] == name
	}
	absent := ['field', 'ready', 'read', 'method', 'foreign', 'static']
	for name in absent {
		assert world.lookup(FileId(1), name).definitions.len == 0
	}
}

fn test_ambiguity_is_preserved_in_deterministic_file_and_source_order() {
	left := indexed(1, 'fn same() {}\nfn same() {}')
	right := indexed(2, 'pub fn same() {}')
	client := indexed(3, 'import lib { same }\nfn same() {}')
	lib := ModuleInput{'lib', [right, left]}
	app := ModuleInput{'app', [client]}
	world := World.new([lib, app])!
	assert lib.files.map(it.file) == [FileId(2), 1]
	matches := world.lookup(FileId(1), 'same').definitions
	assert matches.map(it.id.item.file) == [FileId(1), 1, 2]
	assert matches[0].id != matches[1].id
	first := world.declaration(matches[0].id)?.selection
	second := world.declaration(matches[1].id)?.selection
	assert first.start < second.start
	imported := world.lookup(FileId(3), 'same').definitions
	assert imported.map(it.id.item.file) == [FileId(3), 2]
	reordered := ModuleInput{'lib', [left, right]}
	other := World.new([app, reordered])!
	assert other.lookup(FileId(1), 'same') == world.lookup(FileId(1), 'same')
}

fn test_missing_modules_and_conditional_definitions_remain_unresolved() {
	client := indexed(1, 'import absent { requested }\nfn local() {}')
	input := ModuleInput{'app', [client]}
	world := World.new([input])!
	assert world.lookup(FileId(1), 'local').complete
	assert !world.lookup(FileId(1), 'requested').complete
	assert !world.qualified(FileId(1), 'absent', 'any').complete
	assert !world.lookup(FileId(99), 'local').complete
	conditional := indexed(2, '\$if linux { pub fn f() {} }' +
		' \$else { pub fn f() {} }')
	branches := ModuleInput{'conditional', [conditional]}
	changed := World.new([input, branches])!
	result := changed.lookup(FileId(2), 'f')
	assert !result.complete
	assert result.definitions.len == 2
	assert result.definitions.all(it.modifiers.has(.conditional))
}

fn test_import_cycles_do_not_reexport_selected_bindings_or_recurse() {
	first := indexed(1, 'import second { b }\npub fn a() {}')
	second := indexed(2, 'import first { a }\npub fn b() {}')
	one := ModuleInput{'first', [first]}
	two := ModuleInput{'second', [second]}
	world := World.new([one, two])!
	assert world.lookup(FileId(1), 'b').definitions.len == 1
	assert world.lookup(FileId(2), 'a').definitions.len == 1
	assert world.qualified(FileId(1), 'second', 'a').definitions.len == 0
	assert world.qualified(FileId(2), 'first', 'b').definitions.len == 0
}

fn test_blank_aliases_escaped_names_and_conflicting_aliases() {
	one := indexed(1, 'pub fn @match() {}')
	two := indexed(2, 'pub fn @match() {}')
	client := indexed(3, 'import one as _\n' +
		'import one as api { @match }\nimport two as api')
	first := ModuleInput{'one', [one]}
	second := ModuleInput{'two', [two]}
	app := ModuleInput{'app', [client]}
	world := World.new([first, second, app])!
	assert world.qualified(FileId(3), '_', 'match').definitions.len == 0
	assert world.lookup(FileId(3), 'match').definitions.len == 1
	result := world.qualified(FileId(3), 'api', 'match')
	assert result.definitions.len == 2
	assert result.definitions[0].id.name == '@match'
	selected := world.declaration(result.definitions[0].id)?.selection
	assert selected == one.surface.origins[0].names[0]
}

fn test_invalid_module_inputs_are_rejected() {
	file := indexed(1, 'fn f() {}')
	input := ModuleInput{'app', [file]}
	for path in ['', 'app'] {
		invalid := ModuleInput{path, []&Index{}}
		inputs := [input, invalid]
		message := if _ := World.new(inputs) { '' } else { err.msg() }
		assert message == 'module paths must be nonempty and unique'
	}
}

fn test_duplicate_file_inputs_are_rejected() {
	file := indexed(1, 'fn f() {}')
	input := ModuleInput{'app', [file]}
	other := ModuleInput{'other', [file]}
	World.new([input, other]) or {
		assert err.msg() == 'a file may belong to only one module input'
		return
	}
	assert false
}

fn test_conditional_imports_and_attributes_propagate_uncertainty() {
	library := indexed(1, 'pub fn f() {}\n@[if debug]\npub fn gated() {}')
	client := indexed(2, '\$if linux { import lib { f } }')
	lib := ModuleInput{'lib', [library]}
	app := ModuleInput{'app', [client]}
	world := World.new([lib, app])!
	selected := world.lookup(FileId(2), 'f')
	assert selected.definitions.len == 1
	assert !selected.complete
	assert selected.definitions[0].modifiers.has(.conditional)
	assert !world.qualified(FileId(2), 'lib', 'missing').complete
	assert !world.lookup(FileId(1), 'gated').complete
}

fn test_malformed_imports_do_not_report_a_complete_file_scope() {
	parsed := Parse.file(Lexed.new('import incomplete.\nfn valid() {}'))!
	mut registry := Registry.new(FileId(1))
	file := registry.update(Surface.lower(parsed.tree))!
	input := ModuleInput{'app', [file]}
	world := World.new([input])!
	assert !world.lookup(FileId(1), 'valid').complete
	assert world.lookup(FileId(1), 'valid').definitions.len == 1
}

fn test_comptime_iteration_keeps_the_module_scope_incomplete() {
	source := '\$for field in T.fields { fn generated() {} }\nfn known() {}'
	file := indexed(1, source)
	input := ModuleInput{'app', [file]}
	world := World.new([input])!
	assert !world.lookup(FileId(1), 'known').complete
	assert !world.lookup(FileId(1), 'unknown').complete
	assert world.lookup(FileId(1), 'known').definitions.len == 1
	generated := world.lookup(FileId(1), 'generated').definitions[0]
	assert generated.modifiers.has(.conditional)
}
