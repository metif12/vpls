module resolve

import modules.ast { Children }
import modules.hir { Index, Registry, Surface, TypeRefs }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.vfs { FileId }

fn type_index(file int, source string) &Index {
	parsed := Parse.file(Lexed.new(source)) or { panic(err) }
	assert parsed.diagnostics.len == 0, source
	mut registry := Registry.new(FileId(file))
	return registry.update(Surface.lower(parsed.tree)) or { panic(err) }
}

fn type_input(source string) TypeRefs {
	parsed := Parse.type_expression(Lexed.new(source)) or { panic(err) }
	mut roots := Children.new[ast.TypeRef](parsed.tree.root())
	typ := roots.next() or { panic('missing type root') }
	return TypeRefs.lower(typ)
}

fn test_type_binding_separates_primitives_parameters_and_declarations() {
	file := type_index(1, 'struct Item {}\nstruct T {}\ntype Count = int')
	world := World.new([ModuleInput{'app', [file]}])!
	context := TypeContext.new(FileId(1), ['T'])!
	refs := type_input('fn(T, []Item, map[string]Count) !int')
	bindings := world.bind_types(context, refs)
	assert bindings.builtins.map(it.target) == [Builtin.string_, .int_]
	assert bindings.parameters.len == 1
	parameter := bindings.parameters[0]
	assert bindings.context.parameter(parameter.target).name == 'T'
	assert bindings.references.get(parameter.reference).text == 'T'
	assert bindings.names.len == 2
	assert bindings.names.map(it.target.status) == [TypeStatus.bound, .bound]
	assert bindings.names[0].target.candidates[0].id.name == 'Item'
	assert bindings.names[1].target.candidates[0].id.name == 'Count'
	assert bindings.deferred.len == 0
}

fn test_all_type_declaration_kinds_are_eligible_targets() {
	source := [
		'struct Record {}',
		'union Choice { value int }',
		'enum State { ready }',
		'interface Reader {}',
		'type Alias = int',
	].join('\n')
	file := type_index(1, source)
	world := World.new([ModuleInput{'app', [file]}])!
	context := TypeContext.new(FileId(1), [])!
	refs := type_input('(Record, Choice, State, Reader, Alias)')
	bindings := world.bind_types(context, refs)
	expected := ['Record', 'Choice', 'State', 'Reader', 'Alias']
	assert bindings.names.all(it.target.status == .bound)
	assert bindings.names.len == expected.len
	for index, binding in bindings.names {
		assert binding.target.candidates[0].id.name == expected[index]
	}
}

fn test_type_binding_uses_file_imports_visibility_and_prelude() {
	lib_source := 'pub struct Item {}\nstruct Hidden {}\npub type Alias = int'
	library := type_index(1, lib_source)
	client := type_index(2, 'import lib as api { Alias }')
	sibling := type_index(3, 'fn other() {}')
	prelude := type_index(4, 'pub interface IError { msg() string }')
	inputs := [
		ModuleInput{'app', [client, sibling]},
		ModuleInput{'lib', [library]},
		ModuleInput{'builtin', [prelude]},
	]
	world := World.new(inputs)!
	context := TypeContext.new(FileId(2), [])!
	refs := type_input('(api.Item, Alias, IError, api.Hidden, Missing)')
	bindings := world.bind_types(context, refs)
	expected := [
		TypeStatus.bound,
		.bound,
		.bound,
		.missing,
		.missing,
	]
	assert bindings.names.map(it.target.status) == expected
	item := bindings.names[0].target.candidates[0].id
	span := world.selection(item)?
	assert lib_source[span.start..span.end] == 'Item'
	other_context := TypeContext.new(FileId(3), [])!
	other := world.bind_types(other_context, refs)
	assert other.names[0].target.status == .missing
	assert other.names[1].target.status == .missing
	assert other.names[2].target.status == .bound
}

fn test_wrong_namespace_and_ambiguity_are_not_silently_filtered() {
	first := type_index(1, 'struct Clash {}\nconst value = 1\nfn callable() {}')
	second := type_index(2, 'const Clash = 1')
	app := ModuleInput{'app', [second, first]}
	world := World.new([app])!
	context := TypeContext.new(FileId(1), [])!
	refs := type_input('(Clash, value, callable)')
	bindings := world.bind_types(context, refs)
	expected := [TypeStatus.ambiguous, .not_type, .not_type]
	assert bindings.names.map(it.target.status) == expected
	candidates := bindings.names[0].target.candidates
	assert candidates.map(it.id.item.file) == [FileId(1), 2]
	assert candidates[0].kind == .structure
	assert candidates[1].kind == .constant
}

fn test_unavailable_inputs_and_conditional_types_stay_incomplete() {
	source := 'import absent as api\n' +
		'\$if linux { struct Item {} } \$else { struct Item {} }'
	file := type_index(1, source)
	world := World.new([ModuleInput{'app', [file]}])!
	context := TypeContext.new(FileId(1), [])!
	refs := type_input('(Item, api.Other, IError)')
	bindings := world.bind_types(context, refs)
	assert bindings.names.all(it.target.status == .incomplete)
	assert bindings.names[0].target.candidates.len == 2
	assert bindings.names[1].target.candidates.len == 0
	assert bindings.names[2].target.candidates.len == 0
	missing_context := TypeContext.new(FileId(99), [])!
	missing := world.bind_types(missing_context, refs)
	assert missing.names.all(it.target.status == .incomplete)
}

fn test_foreign_comptime_dependent_and_malformed_paths_are_explicit() {
	file := type_index(1, 'struct Item {}')
	world := World.new([ModuleInput{'app', [file]}])!
	context := TypeContext.new(FileId(1), ['T'])!
	cases := {
		'C.FILE':       TypeStatus.foreign
		'JS.Value':     .foreign
		'\$T':          .comptime
		'T.Element':    .dependent
		'pkg.sub.Item': .dependent
		'pkg.':         .invalid
	}
	for source, expected in cases {
		bindings := world.bind_types(context, type_input(source))
		assert bindings.names.len == 1, source
		assert bindings.names[0].target.status == expected, source
		assert bindings.names[0].target.candidates.len == 0, source
	}
}

fn test_deferred_syntax_and_recovery_are_not_type_name_lookups() {
	world := World.new([])!
	context := TypeContext.new(FileId(1), [])!
	sources := [
		'[n + 1]int',
		'[..]int',
		'typeof(value)',
		'struct { field Missing }',
		'union { field Missing }',
		'[]',
		'^a int',
	]
	for source in sources {
		bindings := world.bind_types(context, type_input(source))
		assert bindings.names.len == 0, source
		assert bindings.deferred.len == 1, source
		assert bindings.parameters.len == 0
	}
}

fn test_parameter_context_normalizes_names_without_mutating_inputs() {
	parameters := ['T', '@U']
	context := TypeContext.new(FileId(1), parameters)!
	assert parameters == ['T', '@U']
	assert context.parameters.map(it.name) == ['T', 'U']
	world := World.new([])!
	bindings := world.bind_types(context, type_input('Box[@U, @T]'))
	assert bindings.parameters.map(it.target.index) == [1, 0]
	assert bindings.builtins.len == 0
	assert bindings.names[0].target.status == .incomplete
	invalid := ['', '_', 'int', 'pkg.T', '\$T', '@T']
	for name in invalid {
		message := if _ := TypeContext.new(FileId(1), ['T', name]) {
			'accepted invalid context'
		} else {
			err.msg()
		}
		assert message == 'type parameters must be distinct non-builtin names'
	}
}

fn test_builtin_spellings_are_symbolic_and_need_no_workspace() {
	world := World.new([])!
	context := TypeContext.new(FileId(1), [])!
	aliases := type_input('(int, i64, byte, u8, uint, usize, voidptr, bool)')
	bindings := world.bind_types(context, aliases)
	expected := [
		Builtin.int_,
		.i64_,
		.u8_,
		.u8_,
		.usize_,
		.usize_,
		.void_pointer,
		.boolean,
	]
	assert bindings.builtins.map(it.target) == expected
	names := builtin_types.keys()
	for name in names {
		intrinsic := world.bind_types(context, type_input(name))
		assert intrinsic.builtins.len == 1, name
		assert intrinsic.builtins[0].target == builtin_types[name]
		assert intrinsic.names.len == 0
	}
	ordinary := world.bind_types(context, type_input('Int'))
	assert ordinary.builtins.len == 0
	assert ordinary.names[0].target.status == .incomplete
}

fn test_local_bindings_shadow_the_prelude_even_when_not_types() {
	app := type_index(1, 'struct Item {}\nconst IError = 1')
	prelude := type_index(2, 'pub struct Item {}\npub interface IError {}')
	inputs := [ModuleInput{'app', [app]}, ModuleInput{'builtin', [prelude]}]
	world := World.new(inputs)!
	context := TypeContext.new(FileId(1), [])!
	bindings := world.bind_types(context, type_input('(Item, IError)'))
	assert bindings.names[0].target.status == .bound
	assert bindings.names[0].target.candidates[0].id.item.file == 1
	assert bindings.names[1].target.status == .not_type
}

fn test_deep_repeated_type_names_bind_without_native_recursion() {
	file := type_index(1, 'struct Box[T] {}')
	world := World.new([ModuleInput{'app', [file]}])!
	context := TypeContext.new(FileId(1), ['T'])!
	depth := 10000
	source := 'Box['.repeat(depth) + 'T' + ']'.repeat(depth)
	bindings := world.bind_types(context, type_input(source))
	assert bindings.names.len == depth
	assert bindings.names.all(it.target.status == .bound)
	assert bindings.parameters.len == 1
	assert bindings.deferred.len == 0
}

fn test_binding_outputs_do_not_mutate_world_or_other_query_results() {
	file := type_index(1, 'struct Item {}')
	world := World.new([ModuleInput{'app', [file]}])!
	context := TypeContext.new(FileId(1), ['T'])!
	refs := type_input('(T, Item, int)')
	mut before := world.bind_types(context, refs)
	after := world.bind_types(context, refs)
	before.names.clear()
	before.parameters.clear()
	assert after == world.bind_types(context, refs)
	assert after.names.len == 1
	assert after.parameters.len == 1
	assert after.context.parameter(after.parameters[0].target).name == 'T'
}

fn test_alias_cycles_bind_to_declarations_without_expansion() {
	file := type_index(1, 'type A = B\ntype B = A')
	world := World.new([ModuleInput{'app', [file]}])!
	context := TypeContext.new(FileId(1), [])!
	refs := type_input('map[A][]B')
	bindings := world.bind_types(context, refs)
	assert bindings.names.len == 2
	assert bindings.names.all(it.target.status == .bound)
	assert bindings.names[0].target.candidates[0].id.name == 'A'
	assert bindings.names[1].target.candidates[0].id.name == 'B'
}

fn test_item_context_inherits_type_parameters_and_their_origins() {
	source := 'struct T {}\nstruct Box[T, @U] {\npub mut:\n value map[T]U\n}'
	index := type_index(1, source)
	owner := index.ids.last()
	context := TypeContext.from(index, owner)!
	world := World.new([ModuleInput{'app', [index]}])!
	bindings := world.bind_types(context, type_input('map[T]@U'))
	assert bindings.parameters.len == 2
	assert bindings.names.len == 0
	assert context.parameters.map(it.name) == ['T', 'U']
	for binding in bindings.parameters {
		parameter := context.parameter(binding.target)
		origin := parameter.origin?
		assert origin.owner == index.ids[2]
		text := source[origin.range.start..origin.range.end]
		assert text.trim_string_left('@') == parameter.name
	}
	assert TypeContext.from(index, index.ids[0])!.parameters.len == 0
}

fn test_method_parameters_shadow_the_enclosing_interface() {
	source := 'interface Mapper[T, U] { map[T, V](x T, y U) V }'
	index := type_index(1, source)
	context := TypeContext.from(index, index.ids.last())!
	world := World.new([ModuleInput{'app', [index]}])!
	bindings := world.bind_types(context, type_input('(T, U, V)'))
	assert context.parameters.map(it.name) == ['T', 'V', 'U']
	expected := [index.ids.last(), index.ids[0], index.ids.last()]
	assert bindings.parameters.len == expected.len
	for slot, binding in bindings.parameters {
		parameter := context.parameter(binding.target)
		assert parameter.origin?.owner == expected[slot]
	}
	parent := TypeContext.from(index, index.ids[0])!
	assert parent.parameters.map(it.name) == ['T', 'U']
	assert parent.parameter(parent.slots['T']).origin?.owner == index.ids[0]
}

fn test_explicit_method_parameters_are_available_in_receiver_types() {
	source := 'struct Box[T] {}\nfn (b Box[T]) get[T](value T) T {}'
	index := type_index(1, source)
	context := TypeContext.from(index, index.ids.last())!
	world := World.new([ModuleInput{'app', [index]}])!
	bindings := world.bind_types(context, type_input('Box[T]'))
	assert bindings.names[0].target.status == .bound
	assert bindings.parameters.len == 1
	parameter := bindings.parameters[0].target
	assert context.parameter(parameter).origin?.owner == index.ids.last()
	manual := TypeContext.new(FileId(1), ['T'])!
	assert manual.parameter(manual.slots['T']).origin == none
}

fn test_invalid_parameter_lists_cannot_fall_back_to_module_types() {
	sources := [
		'fn f[T, @T](x T) {}',
		'fn f[int](x int) {}',
		'fn f[_](x int) {}',
		'fn f[T U](x T) {}',
		'fn f[T(x T) {}',
		'fn f[](x int) {}',
		'interface Box[T, T] { get[T]() T }',
	]
	for source in sources {
		parsed := Parse.file(Lexed.new(source))!
		mut registry := Registry.new(FileId(1))
		index := registry.update(Surface.lower(parsed.tree))!
		TypeContext.from(index, index.ids.last()) or {
			assert err.msg().len > 0
			continue
		}
		assert false, source
	}
}

fn test_context_rejects_foreign_and_removed_item_handles() {
	mut registry := Registry.new(FileId(1))
	parsed := Parse.file(Lexed.new('fn f[T](x T) {}'))!
	before := registry.update(Surface.lower(parsed.tree))!
	empty := Parse.file(Lexed.new(''))!
	after := registry.update(Surface.lower(empty.tree))!
	foreign := type_index(2, 'fn f[T](x T) {}')
	for index in [after, foreign] {
		assert index.item(before.ids[0]) == none
		TypeContext.from(index, before.ids[0]) or {
			assert err.msg() == 'unknown type context owner'
			continue
		}
		assert false
	}
	retained := TypeContext.from(before, before.ids[0])!
	assert retained.parameter(retained.slots['T']).name == 'T'
}

fn test_escaped_keyword_parameters_keep_their_binding_and_source_spelling() {
	source := 'fn f[@map, @fn](value @map) @fn {}'
	index := type_index(1, source)
	context := TypeContext.from(index, index.ids[0])!
	world := World.new([ModuleInput{'app', [index]}])!
	bindings := world.bind_types(context, type_input('(@map, @fn)'))
	assert bindings.parameters.len == 2
	assert bindings.names.len == 0
	for binding in bindings.parameters {
		parameter := context.parameter(binding.target)
		span := parameter.origin?.range
		assert source[span.start..span.end] == '@' + parameter.name
	}
}

fn test_deep_context_ancestry_and_wide_parameter_lists_are_iterative() {
	depth := 3000
	source := 'struct Root[T] { ' + 'next struct { '.repeat(depth) +
		'value T' + ' }'.repeat(depth + 1)
	index := type_index(1, source)
	context := TypeContext.from(index, index.ids.last())!
	assert context.parameters.map(it.name) == ['T']
	assert context.parameter(context.slots['T']).origin?.owner == index.ids[0]
	mut names := []string{cap: 1000}
	for slot in 0 .. 1000 {
		names << 'T${slot}'
	}
	wide := type_index(2, 'fn f[' + names.join(', ') + ']() {}')
	parameters := TypeContext.from(wide, wide.ids[0])!
	assert parameters.parameters.map(it.name) == names
	assert parameters.parameters.len == names.len
}
