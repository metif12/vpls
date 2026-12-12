module resolve

import modules.testkit.semantic { BindingModel }
import modules.project { Module }
import modules.hir { Registry, NameSite }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn verified_bindings(content string, library string) !BindingModel {
	model := BindingModel.read(content, library)!
	bound := model.SourceBindings
	region := bound.semantics
	for site in bound.names.values {
		target := bound.world.source_target(region, site.id.symbol) or {
			panic('missing binding target')
		}
		local := site.id.symbol.owner.file == region.index.file
		declared := local && site.selection == target.selection
		assert (site.id.kind == .declaration) == declared
	}
	return model
}

fn test_binding_reads_value_types_only_for_value_flow_consumers() {
	library := 'pub struct Item {\npub:\nfield int\n}\n' +
		'pub fn make() Item { return Item{} }'
	unused := 'import lib\nfn f() { lib.make() }'
	direct := verified_bindings(unused, library)!
	call := unused.index('make()')?
	assert direct.definition_at(call)?.target.symbol.owner.file == FileId(2)
	used := 'import lib\nfn f() { value := lib.make()\nvalue.field }'
	flow := verified_bindings(used, library)!
	field := used.index('field')?
	target := flow.definition_at(field)?.target
	assert target.symbol.owner.file == FileId(2)
	assert target.selection.start == library.index('field')?
}

fn test_qualified_enum_values_resolve_members_and_unbound_methods() {
	library := 'pub enum Color { «=»red }\n' +
		'pub fn (c Color) «=»paint() {}\n' +
		'pub fn Color.«=»mix() {}\n' +
		'pub fn (c Color) mix() {}\n' +
		'fn (c Color) hide() {}'
	source := 'import lib { Color }\n' +
		'fn f() {\n' +
		'a := Color.«»paint\nb := Color.«»mix\nc := Color.«»red\n' +
		'd := Color.«?»hide\nColor.«?»paint() }'
	verified_bindings(source, library)!
}

fn test_body_module_values_respect_import_visibility_and_ambiguity() {
	library := 'pub fn «=»run() {}\n' +
		'fn hidden() {}\n' +
		'pub fn «=»answer() {}'
	source := 'import lib as api { answer }\n' +
		'const «=»own = 1\n' +
		'fn «=»f() { api.«»run()\napi.«?»hidden()\n' +
		'use(«»answer, «»own)\n«»f()\nC.«?»run()\nJS.«?»run() }'
	verified_bindings(source, library)!
	duplicate := 'import lib { answer }\nconst answer = 0\n' +
		'fn f() { use(answer) }'
	ambiguous := verified_bindings(duplicate, library)!
	assert ambiguous.definition_at(duplicate.index('answer)')?) == none
}

fn test_body_module_fallback_stops_at_local_and_capture_barriers() {
	source := 'const «=»value = 1\nconst err = 2\n' +
		'fn f(value int) { value := 3\nuse(«?»value)\n' +
		'cb := fn () { missing(«?»value) }\n' +
		'bad := fn [absent] () { missing(«?»absent) }\n' +
		'fetch() or { failure(«?»err) } }\n' +
		'fn g() { before(«»value)\nvalue := 4\nafter(value) }'
	bindings := verified_bindings(source, '')!
	content := bindings.content
	implicit := content.index('err) }')?
	assert bindings.names.values.all(it.selection.start != implicit)
	last := bindings.definition_at(content.last_index('value)')?)?
	assert last.target.selection.start == content.index('value := 4')?
}

fn test_global_receivers_and_module_qualifiers_share_a_spelling() {
	library := [
		'__global ( «=»lib Worker; «=»worker = Worker{}; «=»count int )',
		'pub struct Worker { pub: «=»number int }',
		'pub fn (w Worker) «=»ping() {}',
		'pub fn (w Worker) «=method»touch() {}',
		'pub fn «=»touch() {}',
	].join('\n')
	body := [
		'«»count = «»worker.«»number',
		'«»lib.«»ping()',
		'«»worker.«»ping()',
	].join('\n')
	imports := ['lib', 'lib as _', 'lib as api', 'lib { touch }']
	for path in imports {
		verified_bindings('import ${path}\nfn f() { ${body} }', library)!
	}
	calls := '«?»lib.«»touch()\n«»lib.«»ping()\n(«»lib).«method»touch()'
	verified_bindings('import lib\nfn f() { ${calls} }', library)!
	hidden := 'import lib as api\nfn f() { api.«?»worker.«?»ping() }'
	verified_bindings(hidden, library)!
}

fn test_body_module_qualifiers_are_blocked_by_any_lexical_candidate() {
	library := 'pub fn run() {}'
	content := 'import lib as api\nfn f(api int) { api.run()\n' +
		'cb := fn () { api.run() } }\n' +
		'fn g() { api.run() }'
	bindings := verified_bindings(content, library)!
	first := content.index('run()')?
	assert bindings.definition_at(first) == none
	inner := content.index('run() } }')?
	assert bindings.definition_at(inner) == none
	last := bindings.definition_at(content.last_index('run()')?)?
	assert last.target.symbol.owner.file == FileId(2)
}

fn test_body_types_and_closure_signatures_use_lexical_generic_parameters() {
	library := 'pub struct «=»Item {}\n' +
		'pub fn value() {}'
	source := 'import lib as api\n' +
		'fn f[«=»T](x T) {\n' +
		'a := api.«»Item{}\n' +
		'b := []api.Item{}\n' +
		'x is api.«»Item\n' +
		'cb := fn [x] [«=»U](p map[«»T][]«»U) ?api.«»Item {\n' +
		'inner := fn (q «»U) «»T { return x as «»T }\n' +
		'return p as api.«»Item }\n' +
		'x as api.«?»value }'
	verified_bindings(source, library)!
}

fn test_body_types_do_not_resolve_wrong_kinds_or_leak_closure_parameters() {
	source := 'struct «=»Item {}\n' +
		'struct «=»Hidden {}\n' +
		'fn f(x int) {\n' +
		'cb := fn [Hidden](Item «»Item) «»Item {\n' +
		'x as «?»Hidden\nItem as «?»Item }\n' +
		'x as «»Hidden }'
	verified_bindings(source, '')!
}

fn test_body_generic_shadowing_is_local_to_each_closure() {
	header := 'fn f[«=»T](x T) { cb := '
	source := header + 'fn [] [«=inner»T](p «inner»T) «inner»T { return ' +
		'p }\n' +
		'other := fn [] [«=»U](p «»T) «»U { return p }\n' +
		'x as «»T }'
	verified_bindings(source, '')!
}

fn test_body_navigation_skips_fields_and_implicit_initializer_names() {
	source := 'struct «=»Item { «=»field int }\n' +
		'const field = 1\nconst «=»it = 2\n' +
		'fn f(x int) {\n' +
		'__offsetof(«»Item, «»field)\n' +
		'xs := []«»Item{len: 2, init: «»it}\n' +
		'x.«?»field\nx.«?»field.«?»next }'
	verified_bindings(source, '')!
}

fn test_body_bindings_keep_deep_capture_and_type_traversals_iterative() {
	depth := 10000
	content := 'struct Item {}\nfn f(seed int) {' +
		'call(fn [seed] () {'.repeat(depth) + 'use(seed)\nseed as ' +
		'[]'.repeat(depth) + 'Item' + '})'.repeat(depth) + '}'
	bindings := verified_bindings(content, '')!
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
		bindings := verified_bindings(content, library)!
		assert bindings.definition_at(content.last_index('value')?) == none
	}
}

fn test_body_module_calls_keep_names_matching_implicit_array_methods() {
	library := 'pub fn «=»map(x int) {}\n' +
		'pub fn «=»filter(x int) {}'
	source := 'import lib as api\n' +
		'fn f(x int) {\n' +
		'api.«»map(x)\napi.«»filter(x) }'
	verified_bindings(source, library)!
}

fn test_array_argument_names_follow_the_receiver_and_lexical_scope() {
	library := 'pub fn sorted(ok bool) bool { return ok }'
	lines := [
		'import lib',
		'struct Row { «=»score int }',
		'fn (r Row) any(ok bool) bool { return ok }',
		'fn (r Row) map[T](arg T) T { return arg }',
		'fn f(rows []Row, «=»a int, «=»b int, «=»it int) {',
		' rows.sorted(«?»b.«»score < «?»a.«»score)',
		' rows.any(it.any(«?»it.«»score > «»b))',
		' Row{}.any(«»it < «»a)',
		' lib.sorted(«»a < «»b)',
		' _ = «»it',
		'}',
		'fn chain(«=row»it Row) {',
		' Row{}.map(«row»it).any(«row»it.«»score > 0)',
		'}',
	]
	verified_bindings(lines.join('\n'), library)!
}

fn test_array_operations_project_the_actual_element_type() {
	lines := [
		'struct Row { «=»score int }',
		'struct Box { «=»item Row }',
		'fn unwrap(box Box) Row { return box.item }',
		'fn use(box Box, «=»start int) {',
		' rows := [box][«»start..].map(it.«»item)',
		' rows.clone().reverse().first().«»score',
		' rows.filter(it.«»score > 0).last().«»score',
		' [box]!.map(unwrap)[0].«»score',
		' rows.map([it]).map(it[0]).first().«»score',
		' rows.map([it].map(it).first())[0].«»score',
		' next := fn (value Box) Row { return value.«»item }',
		' [box].map(next)[0].«»score',
		' next(box).«»score',
		' entries := map[string]Box{}',
		' entries.clone().values().first().«»item.«»score',
		' entries.values().map(it.«»item)[0].«»score',
		' [box].map(fn (x Box) Row { return x.item })[0].«»score',
		'}',
	]
	verified_bindings(lines.join('\n'), '')!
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
	library := 'pub struct «=»Item {}'
	source := 'import lib as api\n' +
		'fn f[«=»T](x T) {\n' +
		'type «=»Alias = api.«»Item\n' +
		'type Generic[«=»U] = map[«»T]«»U\nx as «»Alias\n' +
		'x as «?»U }'
	verified_bindings(source, library)!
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
	bindings := verified_bindings(content, library)!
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
