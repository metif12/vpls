module resolve

import modules.project { Module }
import modules.hir { Registry, NameSite }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn bound_bodies(content string, library string) SourceBindings {
	mut app := Registry{ file: FileId(1) }
	mut lib := Registry{ file: FileId(2) }
	parsed := EntryPoint.file.source(content) or { panic(err) }
	assert parsed.diagnostics.len == 0, content
	source := app.source(parsed.tree) or { panic(err) }
	dependency := EntryPoint.file.source(library) or { panic(err) }
	index := lib.source(dependency.tree) or { panic(err) }
	inputs := [
		Module[&hir.Index]{'app', [source.index]},
		Module[&hir.Index]{'lib', [index.index]},
	]
	world := World.new(inputs, none) or { panic(err) }
	bound := world.bind_source(source) or { panic(err) }
	for site in bound.names.values {
		target := world.source_target(source, site.id.symbol) or {
			panic('missing binding target')
		}
		local := site.id.symbol.owner.file == source.index.file
		declared := local && target.selection == site.selection
		assert (site.id.kind == .declaration) == declared
	}
	return bound
}

fn (b SourceBindings) check(content string, expected map[string]int) {
	for query, offset in expected {
		position := content.index(query) or { panic(query) }
		link := b.definition_at(position) or {
			assert offset < 0, query
			continue
		}
		assert link.target.selection.start == offset, query
		assert link.source.start == position, query
		assert b.definition_at(link.source.end) == none, query
	}
}

fn test_binding_reads_value_types_only_for_value_flow_consumers() {
	library := 'pub struct Item {\npub:\nfield int\n}\n' +
		'pub fn make() Item { return Item{} }'
	unused := 'import lib\nfn f() { lib.make() }'
	direct := bound_bodies(unused, library)
	call := unused.index('make()')?
	assert direct.definition_at(call)?.target.symbol.owner.file == FileId(2)
	used := 'import lib\nfn f() { value := lib.make()\nvalue.field }'
	flow := bound_bodies(used, library)
	field := used.index('field')?
	target := flow.definition_at(field)?.target
	assert target.symbol.owner.file == FileId(2)
	assert target.selection.start == library.index('field')?
}

fn test_qualified_enum_values_resolve_members_and_unbound_methods() {
	library := 'pub enum Color { red }\n' +
		'pub fn (c Color) paint() {}\npub fn Color.mix() {}\n' +
		'pub fn (c Color) mix() {}\nfn (c Color) hide() {}'
	content := 'import lib { Color }\nfn f() {\na := Color.paint\n' +
		'b := Color.mix\nc := Color.red\nd := Color.hide\nColor.paint() }'
	expected := {
		'paint\n': library.index('paint()')?
		'mix\n':   library.index('mix()')?
		'red\n':   library.index('red }')?
		'hide\n':  -1
		'paint()': -1
	}
	bindings := bound_bodies(content, library)
	bindings.check(content, expected)
}

fn test_body_module_values_respect_import_visibility_and_ambiguity() {
	library := 'pub fn run() {}\nfn hidden() {}\npub const answer = 42'
	content := 'import lib as api { answer }\n' +
		'const own = 1\nfn f() { api.run()\napi.hidden()\n' +
		'use(answer, own)\nf()\nC.run()\nJS.run() }'
	expected := {
		'run()\napi': library.index('run()')?
		'hidden()\n': -1
		'answer,':    library.index('answer')?
		'own)':       content.index('own =')?
		'f()\nC':     content.index('f() {')?
		'run()\nJS':  -1
		'run() }':    -1
	}
	bound_bodies(content, library).check(content, expected)
	duplicate := 'import lib { answer }\nconst answer = 0\n' +
		'fn f() { use(answer) }'
	ambiguous := bound_bodies(duplicate, library)
	assert ambiguous.definition_at(duplicate.index('answer)')?) == none
}

fn test_body_module_fallback_stops_at_local_and_capture_barriers() {
	content := 'const value = 1\nconst err = 2\n' +
		'fn f(value int) { value := 3\nuse(value)\n' +
		'cb := fn () { missing(value) }\n' +
		'bad := fn [absent] () { missing(absent) }\n' +
		'fetch() or { failure(err) } }\n' +
		'fn g() { before(value)\nvalue := 4\nafter(value) }'
	expected := {
		'value)\ncb':    -1
		'value) }\nbad': -1
		'absent) }':     -1
		'err) }':        -1
		'value)\nvalue': content.index('value =')?
		'value) }':      -1
	}
	bindings := bound_bodies(content, '')
	bindings.check(content, expected)
	implicit := content.index('err) }')?
	assert bindings.names.values.all(it.selection.start != implicit)
	last := bindings.definition_at(content.last_index('value)')?)?
	assert last.target.selection.start == content.index('value := 4')?
}

fn test_body_module_qualifiers_are_blocked_by_any_lexical_candidate() {
	library := 'pub fn run() {}'
	content := 'import lib as api\nfn f(api int) { api.run()\n' +
		'cb := fn () { api.run() } }\n' +
		'fn g() { api.run() }'
	bindings := bound_bodies(content, library)
	first := content.index('run()')?
	assert bindings.definition_at(first) == none
	inner := content.index('run() } }')?
	assert bindings.definition_at(inner) == none
	last := bindings.definition_at(content.last_index('run()')?)?
	assert last.target.symbol.owner.file == FileId(2)
}

fn test_body_types_and_closure_signatures_use_lexical_generic_parameters() {
	library := 'pub struct Item {}\npub fn value() {}'
	content := 'import lib as api\nfn f[T](x T) {\n' +
		'a := api.Item{}\nb := []api.Item{}\nx is api.Item\n' +
		'cb := fn [x] [U](p map[T][]U) ?api.Item {\n' +
		'inner := fn (q U) T { return x as T }\n' +
		'return p as api.Item }\nx as api.value }'
	outer := content.index('[T]')? + 1
	inner := content.index('[U]')? + 1
	expected := {
		'Item{}':  library.index('Item')?
		'Item\n':  library.index('Item')?
		'T][]':    outer
		'U)':      inner
		'Item {':  library.index('Item')?
		'U) T':    inner
		'T {':     outer
		'T }':     outer
		'Item }':  library.index('Item')?
		'value }': -1
	}
	bound_bodies(content, library).check(content, expected)
}

fn test_body_types_do_not_resolve_wrong_kinds_or_leak_closure_parameters() {
	content := 'struct Item {}\nstruct Hidden {}\n' +
		'fn f(x int) {\ncb := fn [Hidden](Item Item) Item {\n' +
		'x as Hidden\nItem as Item }\nx as Hidden }'
	item := content.index('Item {}')?
	expected := {
		'Item) Item': item
		'Item {\n':   item
		'Hidden\n':   -1
		'Item }':     -1
		'Hidden }':   content.index('Hidden {}')?
	}
	bindings := bound_bodies(content, '')
	bindings.check(content, expected)
}

fn test_body_generic_shadowing_is_local_to_each_closure() {
	content := 'fn f[T](x T) { cb := fn [] [T](p T) T { return p }\n' +
		'other := fn [] [U](p T) U { return p }\nx as T }'
	outer := content.index('[T]')? + 1
	expected := {
		'T) T': content.index('[] [T]')? + 4
		'T {':  content.index('[] [T]')? + 4
		'T) U': outer
		'U {':  content.index('[U]')? + 1
		'T }':  outer
	}
	bound_bodies(content, '').check(content, expected)
}

fn test_body_navigation_skips_fields_and_implicit_initializer_names() {
	content := 'struct Item { field int }\nconst field = 1\n' +
		'const it = 2\nfn f(x int) {\n' +
		'__offsetof(Item, field)\n' +
		'xs := []Item{len: 2, init: it}\nx.field\nx.field.next }'
	expected := {
		'Item,':      content.index('Item {')?
		'field)':     content.index('field int')?
		'Item{len':   content.index('Item {')?
		'it}':        content.index('it =')?
		'field\n':    -1
		'field.next': -1
		'next }':     -1
	}
	bound_bodies(content, '').check(content, expected)
}

fn test_body_bindings_keep_deep_capture_and_type_traversals_iterative() {
	depth := 10000
	content := 'struct Item {}\nfn f(seed int) {' +
		'call(fn [seed] () {'.repeat(depth) + 'use(seed)\nseed as ' +
		'[]'.repeat(depth) + 'Item' + '})'.repeat(depth) + '}'
	bindings := bound_bodies(content, '')
	local := bindings.definition_at(content.index('use(seed)')? + 4)?
	assert local.target.selection.start == content.index('seed int')?
	typ := bindings.definition_at(content.last_index('Item')?)?
	assert typ.target.selection.start == content.index('Item {}')?
}

fn test_body_module_values_respect_conditional_and_missing_imports() {
	body := '\nfn f() { use(value) }'
	cases := {
		'$if linux { const value = 1 }': ''
		'import absent { value }':       ''
		'import lib { value }':          '$if linux { pub const value = 1 }'
	}
	for header, library in cases {
		content := header + body
		bindings := bound_bodies(content, library)
		assert bindings.definition_at(content.last_index('value')?) == none
	}
}

fn test_body_module_calls_keep_names_matching_implicit_array_methods() {
	library := 'pub fn map(x int) {}\npub fn filter(x int) {}'
	content := 'import lib as api\nfn f(x int) {\n' +
		'api.map(x)\napi.filter(x) }'
	expected := {
		'map(x)':    library.index('map(')?
		'filter(x)': library.index('filter(')?
	}
	bound_bodies(content, library).check(content, expected)
}

fn test_body_values_use_builtin_fallback_only_after_module_lookup() {
	content := 'fn f() { builtin_fn()\nshared_name()\n' +
		'{ builtin_fn := 1\nbuiltin_fn() } }\nconst shared_name = 1'
	parsed := EntryPoint.file.source(content)!
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	library := 'pub fn builtin_fn() {}\npub fn shared_name() {}'
	declared := EntryPoint.file.source(library)!
	mut builtins := Registry{ file: FileId(2) }
	builtin := builtins.source(declared.tree)!.index
	inputs := [
		Module[&hir.Index]{'app', [source.index]},
		Module[&hir.Index]{'builtin', [builtin]},
	]
	world := World.new(inputs, none)!
	bindings := world.bind_source(source)!
	first := bindings.definition_at(content.index('builtin_fn()')?)?
	assert first.target.symbol.owner.file == FileId(2)
	shadowed := bindings.definition_at(content.index('shared_name()')?)?
	assert shadowed.target.symbol.owner.file == FileId(1)
	local := bindings.definition_at(content.last_index('builtin_fn()')?)?
	assert local.target.selection.start == content.index('builtin_fn :=')?
}

fn test_local_alias_type_references_use_the_declarations_own_generics() {
	library := 'pub struct Item {}'
	content := 'import lib as api\nfn f[T](x T) {\n' +
		'type Alias = api.Item\n' +
		'type Generic[U] = map[T]U\nx as Alias\nx as U }'
	expected := {
		'Item\n':  library.index('Item')?
		'T]U':     content.index('f[T]')? + 2
		'U\nx':    content.index('Generic[U]')? + 8
		'Alias\n': content.index('Alias =')?
		'U }':     -1
	}
	bound_bodies(content, library).check(content, expected)
}

fn test_body_binding_uses_explicit_bodies_and_compatible_declaration_positions() {
	content := 'fn f(seed int) { use(seed) }'
	parsed := EntryPoint.file.source(content)!
	mut registry := Registry{ file: FileId(1) }
	before := registry.source(parsed.tree)!
	world := World.new([Module[&hir.Index]{'app', [before.index]}], none)!
	bindings := world.bind_source(before)!
	point := content.index('use(seed)')? + 4
	link := bindings.definition_at(point)?
	same := registry.source(EntryPoint.file.source(content.clone())!.tree)!
	assert voidptr(same.index) == voidptr(before.index)
	assert (world.bind_source(same)!).names == bindings.names
	changed := content.replace('use(seed)', 'use(1234)')
	after := registry.source(EntryPoint.file.source(changed)!.tree)!
	assert voidptr(after.index) == voidptr(before.index)
	assert world.bind_source(after)!.definition_at(point) == none
	shifted := registry.source(EntryPoint.file.source('\n' + changed)!.tree)!
	if _ := world.bind_source(shifted) {
		assert false
	}
	empty := World.new([]Module[&hir.Index]{}, none)!
	if _ := empty.bind_source(before) {
		assert false
	}
	assert bindings.definition_at(point)? == link
}

fn test_embedded_type_binding_precedes_its_field_declaration_at_equal_offsets() {
	content := 'import lib\nstruct Outer { lib.Row }\n' +
		'fn f(x Outer) { x.Row }'
	point := content.index('Row }')?
	declaration := 'pub struct Row {}'
	padding := point - declaration.index('Row')?
	library := ' '.repeat(padding) + declaration
	bindings := bound_bodies(content, library)
	typ := bindings.definition_at(point)?.target
	assert typ.symbol.owner.file == FileId(2)
	assert typ.selection.start == point
	assert NameSite.at(bindings.names.values, point)?.id.symbol == typ.symbol
	member := bindings.definition_at(content.last_index('Row')?)?.target
	assert member.symbol.owner.file == FileId(1)
	assert member.selection.start == point
	assert member.symbol != typ.symbol
	mut overlapping := 0
	for site in bindings.names.values {
		overlapping += int(site.selection.start == point)
	}
	assert overlapping == 2
}
