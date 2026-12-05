module hir

import modules.testkit.semantic
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn body_source(content string) Region {
	parsed := EntryPoint.file.source(content) or { panic(err) }
	assert parsed.diagnostics.len == 0, content
	mut registry := Registry{ file: FileId(1) }
	return registry.source(parsed.tree) or { panic(err) }
}

fn test_body_input_slots_follow_live_references_across_empty_words() {
	required := [0, 63, 64, 71, 320, 511]
	mut refs := []Reference{len: 520}
	for id in required { refs[id].needed = true }
	inputs := BodyInputs.from(refs)
	assert inputs.len == required.len
	for id, ref in refs {
		slot := inputs.slot(ReferenceId{id}) or {
			assert !ref.needed
			continue
		}
		assert required[slot] == id
	}
	assert inputs.slot(ReferenceId{-1}) == none
	assert inputs.slot(ReferenceId{refs.len}) == none
}

fn test_membership_shorthands_link_directly_to_the_same_subject() {
	rows := ['.red'].repeat(128).join(', ')
	body := body_source('fn f(t Tone) { if t in [${rows}] {} }').bodies[0]
	members := body.references.filter(it.kind == .pattern)
	assert members.len == 128
	assert members.all(it.slot == members[0].slot)
	assert members.all(it.source == .reference)
	assert body.operands.len == 0
}

fn test_member_edges_keep_typed_reference_handles() {
	content := 'fn f() { api.Color.red
api.Item{value: 1}
' +
		'__offsetof(api.Item, value) }'
	body := body_source(content).bodies[0]
	sites := semantic.reference_sites(body)
	for site in sites {
		receiver := body.reference(site.id).operand(body) or { continue }
		if receiver !is ValueOrigin { continue }
		root := (receiver as ValueOrigin).reference() or { continue }
		inputs := sites.filter(it.id == root)
		assert inputs.len == 1
		assert inputs[0].selection.start < site.selection.start
	}
	assert body.references.filter(it.kind == .field).len == 1
	assert body.references.filter(it.kind == .layout_field).len == 1
}

fn test_language_regions_keep_semantics_separate_from_positions() {
	content := 'const base = 4\nenum Code { first = base\nsecond = first }\n' +
		'fn f[T](db int) { $for field in T.fields {\n' +
		'sql db { insert field into Code } } }'
	before := body_source(content)
	after := body_source('// 中😀\n' + content.replace('in T', 'in /*😀*/ T'))
	assert before.bodies.len == 3
	assert after.bodies.len == before.bodies.len
	for index, body in before.bodies {
		expected_body := after.bodies[index]
		assert body.scopes == expected_body.scopes
		assert body.projections == expected_body.projections
		assert body.annotations == expected_body.annotations
		assert body.locals == expected_body.locals
		assert body.references == expected_body.references

		assert body.types == expected_body.types
		assert body.range != after.bodies[index].range
	}
}

fn test_body_semantics_are_separate_from_source_positions() {
	content := 'fn (s Item) f(x int) { y := x\nuse(s, y) }'
	before := body_source(content)
	changed := '// 中😀\n' + content.replace('y := x', 'y /* 中 */ := x')
	after := body_source(changed)
	first := before.bodies[0]
	second := after.bodies[0]
	assert first.scopes == second.scopes
	assert first.projections == second.projections
	assert first.annotations == second.annotations
	assert first.locals == second.locals
	assert first.references == second.references

	assert first.types == second.types
	assert semantic.reference_sites(first) != semantic.reference_sites(second)
	assert semantic.local_sites(first) != semantic.local_sites(second)
	assert before.index.surface.items == after.index.surface.items
	names := ['s', 'x', 'y']
	kinds := [LocalKind.receiver, .parameter, .variable]
	assert first.locals.map(it.name) == names
	assert first.locals.map(it.kind) == kinds
	expected := ['Item', 'int', 'x', 's', 'y', 'use']
	assert first.references.map(it.name) == expected
	assert first.locals[2].visible == 3
	for site in semantic.local_sites(first) {
		selection := first.local_sites.selection(site.id)?
		assert selection == site.selection
		assert content[selection.start..selection.end] ==
			first.local(site.id).name
	}
}

fn test_body_scopes_and_qualified_references_keep_distinct_origins() {
	content := 'fn f(x int) { if x > 0 { y := x\nuse(y) }\n' +
		'use(x.field, Foo{field: x}) }'
	source := body_source(content).bodies[0]
	body := source
	assert body.scopes.len == 1
	root := body.locals[0].scope
	inner := body.locals[1].scope
	assert body.contains(root, inner)
	assert !body.contains(inner, root)
	names := [
		'int',
		'x',
		'x',
		'y',
		'use',
		'Foo',
		'x',
		'field',
		'use',
		'field',
		'x',
	]
	receiver := body.references[7].operand(body)?
	assert receiver is ValueOrigin
	assert body.reference((receiver as ValueOrigin).reference()?).name == 'x'
	assert body.references.map(it.name) == names
	assert body.references[5].kind == .type_name
	for site in semantic.reference_sites(source) {
		found := source.reference_sites.at(site.selection.start)?
		assert found == site
		assert source.reference_sites.at(site.selection.end) == none
	}
	assert source.reference_sites.at(-1) == none
	assert source.local_sites.at(content.len) == none
}

fn test_parallel_writes_and_reads_keep_source_order() {
	content := 'fn f(mut a int, mut b int) { a, b = b, a }'
	body := body_source(content).bodies[0]
	refs := body.references.filter(it.kind in [.write, .value])
	assert refs.map(it.name) == ['a', 'b', 'b', 'a']
	kinds := [ReferenceKind.write, .write, .value, .value]
	assert refs.map(it.kind) == kinds
}

fn test_body_ids_and_initializers_keep_function_ownership() {
	content := 'fn first(a int) { x := if a > 0 { y := a\ny } else { a } }\n' +
		'fn second(a int) { z := a }'
	source := body_source(content)
	assert source.bodies.len == 2
	assert source.bodies[0].owner == source.index.id(0)
	assert source.bodies[1].owner == source.index.id(1)
	first := source.bodies[0]
	assert first.locals.map(it.name) == ['a', 'y', 'x']
	sites := semantic.local_sites(first)
	assert sites.map(first.local(it.id).name) == ['a', 'x', 'y']
	assert source.bodies[1].locals.map(it.name) == ['a', 'z']
}

fn test_body_lowering_uses_an_explicit_stack() {
	depth := 20000
	content := 'fn f(x int) {' + '{'.repeat(depth) + 'use(x)' +
		'}'.repeat(depth) + '}'
	source := body_source(content).bodies[0]
	assert source.scopes.len == depth
	assert source.locals.len == 1
	assert source.references.map(it.name) == ['int', 'x', 'use']
	outer := source.locals[0].scope
	inner := source.references[1].scope
	assert source.contains(outer, inner)
}

fn test_body_lowering_recovers_without_inventing_member_bindings() {
	cases := [
		'fn f(x int) { obj.field := x\nuse(obj) }',
		'fn f(x int) { values[0] := x\nuse(values) }',
		'fn f(x int) { mut broken\nuse(x) }',
		'fn f(x int) { y := ',
	]
	for content in cases {
		parsed := EntryPoint.file.source(content)!
		mut registry := Registry{ file: FileId(1) }
		source := registry.source(parsed.tree)!
		body := source.bodies[0]
		assert body.locals.all(it.name !in ['obj', 'values'])
		assert body.locals[0].name == 'x'
	}
}

fn test_body_sparse_origins_keep_implicit_and_capture_bindings_distinct() {
	content := 'fn f(x int) { if value := get(x) {\n' +
		'cb := fn [value] (p int) { use(value, p) }\n' +
		'} else { failure(err) } }'
	source := body_source(content).bodies[0]
	body := source
	expected_kinds := [
		LocalKind.parameter,
		.guard,
		.implicit,
		.capture,
		.parameter,
		.variable,
	]
	expected_origins := {
		LocalKind.parameter: true
		.guard:              true
		.implicit:           false
		.capture:            false
		.variable:           true
	}
	assert body.locals.map(it.kind) == expected_kinds
	mut ids := []LocalId{}
	for id in body.declarations() {
		ids << id
		present := source.local_sites.selection(id) != none
		assert present == expected_origins[body.local(id).kind]
	}
	captures := ids.filter(body.local(it).kind == .capture)
	implicit := ids.filter(body.local(it).kind == .implicit)
	assert captures.len == 1
	assert implicit.len == 1
	reference := body.local(captures[0]).capture_reference()?
	assert body.reference(reference).name == body.local(captures[0]).name
	assert body.local(implicit[0]).name == 'err'
}

fn test_guard_and_closure_body_facts_ignore_trivia() {
	content := 'fn f(x int) { if value := get(x) {\n' +
		'cb := fn [value] (p int) { use(value, p) } } }'
	before := body_source(content).bodies[0]
	changed := '// 中😀\n' + content.replace('get(x)', 'get( /* 中 */ x)')
	after := body_source(changed).bodies[0]
	assert before.scopes == after.scopes
	assert before.projections == after.projections
	assert before.annotations == after.annotations
	assert before.locals == after.locals
	assert before.references == after.references

	assert before.types == after.types
	assert semantic.local_sites(before) != semantic.local_sites(after)
	assert semantic.reference_sites(before) != semantic.reference_sites(after)
}

fn test_scope_indexing_preserves_guard_initializers_as_siblings() {
	content := 'fn f(x int) { if value := if true { x } else { x }\n' +
		'{ use(value) } else { use(x) } }'
	body := body_source(content).bodies[0]
	guard := body.locals.filter(it.kind == .guard)[0]
	init := body.references[1]
	assert init.name == 'x'
	assert !body.contains(guard.scope, init.scope)
	assert body.contains(body.locals[0].scope, init.scope)
}

fn test_binding_recovery_never_declares_members_as_guard_variables() {
	content := 'fn f(object int) { if object.field := next() { use(object) } }'
	source := body_source(content).bodies[0]
	assert source.locals.filter(it.kind == .guard).len == 0
}

fn test_body_type_and_value_paths_keep_trivia_out_of_semantics() {
	content := 'import lib as api\nfn f[T](x T) {\n' +
		'a := api.Item[T]{}\ncb := fn (p api.Item) T { return x as T } }'
	before := body_source(content).bodies[0]
	changed := '// 中😀\n' + content.replace('api.', 'api. /* 中 */ ')
	after := body_source(changed).bodies[0]
	assert before.scopes == after.scopes
	assert before.projections == after.projections
	assert before.annotations == after.annotations
	assert before.locals == after.locals
	assert before.references == after.references

	assert before.types == after.types
	assert semantic.reference_sites(before) != semantic.reference_sites(after)
	assert semantic.local_sites(before) != semantic.local_sites(after)
	kinds := before.locals.map(it.kind)
	assert kinds.contains(.type_parameter)
	names := before.references.filter(it.kind == .type_name)
	assert names.filter(it.name == 'Item' && it.source != .none).len == 2
}

fn test_initializer_bodies_own_disjoint_regions_and_ignore_trivia() {
	content := 'struct Item {}\nconst cb = fn (p Item) Item { return p }\n' +
		'struct Box[T] { field T = make[T]() }\n' +
		'fn f(index int) { a := []int{len: index, init: index} }'
	before := body_source(content)
	changed := '// 中😀\n' + content.replace('=', '= /* 中 */ ')
	after := body_source(changed)
	assert before.bodies.len == 3
	assert before.bodies.len == after.bodies.len
	for slot, region in before.bodies {
		expected_body := after.bodies[slot]
		assert region.scopes == expected_body.scopes
		assert region.projections == expected_body.projections
		assert region.annotations == expected_body.annotations
		assert region.locals == expected_body.locals
		assert region.references == expected_body.references

		assert region.types == expected_body.types
		assert region.range != after.bodies[slot].range
		previous := semantic.reference_sites(region)
		assert previous != semantic.reference_sites(expected_body)
	}
	assert before.bodies[0].range.end <= before.bodies[1].range.start
	assert before.bodies[1].range.end <= before.bodies[2].range.start
}

fn test_array_index_shadowing_selects_each_actual_implicit_binding() {
	content := 'fn f(index int) {\n' +
		'a := [][]int{len: index, init: []int{len: index, init: index}} }'
	body := body_source(content).bodies[0]
	mut uses := []ReferenceId{}
	for site in semantic.reference_sites(body) {
		if body.reference(site.id).name == 'index' {
			uses << site.id
		}
	}
	mut locals := []LocalId{}
	for id in body.declarations() {
		if body.local(id).name == 'index' {
			locals << id
		}
	}
	assert locals.len == 3
	assert uses.len == 3
	for i, use in uses {
		assert body.resolve(use)? == locals[i]
	}
	assert body.local_sites.selection(locals[1]) == none
	assert body.local_sites.selection(locals[2]) == none
}

fn test_concurrent_regions_keep_semantics_separate_from_trivia() {
	content := 'fn f(input chan int, state int) { lock state { select {\n' +
		'value := <-input { asm amd64 { ; =r (value)\n; r (state)\n} }\n' +
		'else { fallback(state) } } } }'
	before := body_source(content).bodies[0]
	changed := '// 中😀\n' + content.replace('<-input', '<- /* 中 */ input')
	after := body_source(changed).bodies[0]
	assert before.scopes == after.scopes
	assert before.projections == after.projections
	assert before.annotations == after.annotations
	assert before.locals == after.locals
	assert before.references == after.references

	assert before.types == after.types
	assert semantic.reference_sites(before) != semantic.reference_sites(after)
	assert semantic.local_sites(before) != semantic.local_sites(after)
	kinds := before.locals.map(it.kind)
	assert kinds == [LocalKind.parameter, .parameter, .receive]
}

fn test_select_headers_and_bodies_have_distinct_scope_ownership() {
	content := 'fn f(value chan int) { select {\n' +
		'value := <-value { use(value) }\nelse { use(value) } } }'
	body := body_source(content).bodies[0]
	mut ids := []LocalId{}
	for id in body.declarations() {
		ids << id
	}
	sites := semantic.reference_sites(body)
	uses := sites.filter(body.reference(it.id).name == 'value')
	assert ids.len == 2
	assert uses.len == 3
	assert body.local(ids[1]).kind == .receive
	expected := [ids[0], ids[1], ids[0]]
	for i, site in uses {
		assert body.resolve(site.id)? == expected[i]
	}
}

fn test_local_type_edges_keep_signature_origins_separate() {
	content := 'struct Record[T] { value T }\n' +
		'fn (self Record[int]) f(input &Record[int], array []Record[int]) {\n' +
		'local := Record[int]{}\ncb := fn [local] () { local.value } }'
	source := body_source(content).bodies[0]
	body := source
	mut names := []string{}
	for id in body.declarations() {
		origin := body.types.get(id) or { continue }
		assert body.local(id).visible > origin.reference()?.index
		assert body.reference(origin.reference()?).name == 'Record'
		names << body.local(id).name
	}
	assert names == ['self', 'input', 'array', 'local']
	for site in semantic.reference_sites(source) {
		assert body.reference(site.id).kind != .signature_type
	}
	header := content.index('self Record')? + 'self '.len
	assert body.reference_sites.at(header) == none
	local := content.index(':= Record')? + ':= '.len
	site := body.reference_sites.at(local)?
	assert body.reference(site.id).name == 'Record'
}

fn test_expression_origins_preserve_projections_and_trivia_independence() {
	content := 'fn f(input Row) { copied := input\n' +
		'constructed := &(Row{})\ncalled := api.make()\n' +
		'((called)).leaf.value }'
	before := body_source(content).bodies[0]
	after := body_source(content.replace('.', ' /*中😀*/ .')).bodies[0]
	assert before.scopes == after.scopes
	assert before.projections == after.projections
	assert before.annotations == after.annotations
	assert before.locals == after.locals
	assert before.references == after.references

	assert before.types == after.types
	assert semantic.reference_sites(before) != semantic.reference_sites(after)
	body := before
	mut uses := map[string][]ValueUse{}
	for id in body.declarations() {
		origin := body.types.get(id) or { continue }
		projections := body.projections[origin.start..origin.end]
		uses[body.local(id).name] = projections
		assert body.local(id).visible > origin.reference()?.index
	}
	annotation := [ValueUse.typed]
	copy := []ValueUse{}
	address := [ValueUse.construct, .address]
	call := [ValueUse.call]
	expected := {
		'input':       annotation
		'copied':      copy
		'constructed': address
		'called':      call
	}
	assert uses == expected
}

fn test_value_classification_preserves_operator_and_bracket_meaning() {
	plain := []ValueUse{}
	address := [ValueUse.address]
	dereference := [ValueUse.dereference]
	option := [ValueUse.option]
	result := [ValueUse.result]
	index := [ValueUse.index]
	checked := [ValueUse.checked_index]
	call := [ValueUse.application, .call]
	generic_call := [ValueUse.specialize, .call]
	expected := {
		'input':          plain
		'&input':         address
		'*input':         dereference
		'input?':         option
		'input!':         result
		'input[index]':   index
		'input[index]!':  checked
		'input[index]()': call
		'input[[]int]()': generic_call
	}
	for expression, projections in expected {
		content := 'fn f(input Row) { value := ${expression} }'
		body := body_source(content).bodies[0]
		local := LocalId{body.locals.len - 1}
		origin := body.types.get(local)?
		actual := body.projections[origin.start..origin.end]
		assert actual == projections, expression
	}
	for expression in ['!input', '-input', '~input', 'input++'] {
		content := 'fn f(input Row) { value := ${expression} }'
		body := body_source(content).bodies[0]
		local := LocalId{body.locals.len - 1}
		assert body.types.get(local) == none, expression
	}
}

fn test_body_names_share_owned_storage_after_unescaping() {
	content := 'fn f(@type int) { copy := @type\nuse(copy) }'.clone()
	body := body_source(content).bodies[0]
	assert body.locals.map(it.name) == ['type', 'copy']
	assert body.references.map(it.name) == ['int', 'type', 'copy', 'use']
	start := uint(content.str)
	end := start + uint(content.len)
	mut names := body.locals.map(it.name)
	names << body.references.map(it.name)
	for name in names {
		address := uint(name.str)
		assert address < start || address >= end
	}
	assert body.locals[0].name.str == body.references[1].name.str
	assert body.locals[1].name.str == body.references[2].name.str
}

fn test_local_origins_preserve_ids_after_implicit_and_capture_bindings() {
	handler := 'fn f() { value := read() or { 0 }\n' +
		'next := value\nuse(next) }'
	guard := 'fn f() { if value := read() { use(value) } else {}\n' +
		'next := 1\nuse(next) }'
	capture := 'fn f() { value := 1\n' +
		'copy := fn [value] () { next := value\nuse(next) } }'
	array := 'fn f() { values := []int{len: 2, init: index}\n' +
		'next := values\nuse(next) }'
	for content in [handler, guard, capture, array] {
		assert_local_origins(content)
	}
}

fn assert_local_origins(content string) {
	source := body_source(content).bodies[0]
	for id in source.declarations() {
		kind := source.local(id).kind
		if kind in [.implicit, .capture] {
			assert source.local_sites.selection(id) == none, content
		}
	}
}

fn region_source(content string) Region {
	parsed := EntryPoint.file.source(content) or { panic(err) }
	mut registry := Registry{ file: FileId(1) }
	return registry.source(parsed.tree) or { panic(err) }
}

fn test_body_inputs_select_only_owned_initializer_regions() {
	content := 'const callback = fn (x int) int { return x }\n' +
		'__global ( size int = count\n plain int )\n' +
		'struct Box { field int = factory()\n empty int }'
	source := region_source(content)
	bodies := source.bodies.map(content[it.range.start..it.range.end])
	values := bodies.map(it.trim_space())
	assert values == ['fn (x int) int { return x }', 'count', 'factory()']
	missing := region_source('const x\n__global x int\nstruct S { x int }')
	assert missing.bodies.len == 0
}

fn test_array_fields_bind_index_only_inside_the_initializer() {
	content := 'fn f() { _ = []int{cap: capacity, init: index, ' +
		'len: size, unknown: other} }'
	body := body_source(content).bodies[0]
	uses := body.references.filter(it.kind == .value && it.name != '_')
	assert uses.map(it.name) == ['capacity', 'index', 'size']
	assert body.locals.len == 1
	assert body.locals[0].name == 'index'
	assert body.locals[0].kind == .implicit
	index_name := 'index'
	for site in semantic.reference_sites(body) {
		name := body.reference(site.id).name
		visible := body.names_at(site.id).visible(index_name) != none
		assert visible == (name == 'index')
	}
}

fn test_select_regions_keep_headers_outside_receive_binding_scopes() {
	content := 'fn f() { select {\n' +
		'value := <-input { use(value) }\n' +
		'value = <-input { use(value) }\n' +
		'output <- value { done() }\n' +
		'delay { expired() }\nelse { idle() } } }'
	body := body_source(content).bodies[0]
	assert body.locals.filter(it.kind == .receive).map(it.name) == ['value']
	names := body.references.map(it.name)
	expected := [
		'input',
		'value',
		'use',
		'value',
		'input',
		'value',
		'use',
		'output',
		'value',
		'done',
		'delay',
		'expired',
		'idle',
	]
	assert names == expected
}

fn test_receive_refinement_rejects_invalid_declaration_shapes() {
	headers := [
		'value := 1',
		'value := (<-input)',
		'value := <-input or { 0 }',
		'object.field := <-input',
		'values[0] := <-input',
		'value := <-;',
	]
	for header in headers {
		source := region_source('fn f() { select { ${header} {} } }')
		for body in source.bodies {
			assert body.locals.filter(it.kind == .receive).len == 0
		}
	}
}

fn test_assembly_regions_ignore_selectors_aliases_and_templates() {
	content := 'fn f() { asm amd64 {\n mov result, input\n' +
		'; "=r" (result) as output\n' +
		'; [named] "r" (values[index + 1]) as input\n' +
		'; memory\n; done\n} }'
	body := body_source(content).bodies[0]
	assert body.references.map(it.name) == ['result', 'values', 'index']
	broken := region_source('fn f() { asm amd64 { ; =r result\n } }')
	assert broken.bodies[0].references.len == 0
}

fn test_reflection_bindings_exclude_the_iterable_and_missing_operands() {
	content := 'fn f[T]() { $for index, field in T.fields { use(field) } }'
	body := body_source(content).bodies[0]
	locals := body.locals.filter(it.kind == .reflection)
	assert locals.map(it.name) == ['index', 'field']
	plain := body_source('fn f() { $for field in items { use(field) } }')
	bindings := plain.bodies[0].locals.filter(it.kind == .reflection)
	assert bindings.map(it.name) == ['field']
	headers := ['\$for field in', '\$for field', '\$for in']
	for header in headers {
		source := region_source('fn f() { ${header} {} }')
		for value in source.bodies {
			assert value.locals.filter(it.kind == .reflection).len == 0
		}
	}
}

fn test_sql_regions_exclude_unmodeled_field_expressions() {
	query := 'select field from Row where field == value'
	content := 'fn f() { sql db { ${query}\n' +
		'limit size offset start\ninsert value into Row\n' +
		'dynamic update Row set changes\nupdate Row set field = value } }'
	body := body_source(content).bodies[0]
	values := body.references.filter(it.kind == .value).map(it.name)
	types := body.references.filter(it.kind == .type_name).map(it.name)
	assert values == ['db', 'size', 'start', 'value', 'changes']
	assert types == ['Row', 'Row', 'Row', 'Row']
}

fn test_enum_regions_include_implicit_values_and_explicit_references() {
	content := 'enum Code { first = base\nsecond\nthird = first }'
	source := body_source(content)
	assert source.bodies.len == 1
	body := source.bodies[0]
	assert body.locals.len == 0
	variants := source.index.surface.items.filter(it.kind == .enum_variant)
	assert variants.map(it.names[0]) == ['first', 'second', 'third']
	assert body.references.map(it.name) == ['base', 'first']
	assert content[body.range.start..body.range.end].trim_space() ==
		'{ first = base\nsecond\nthird = first }'
}

fn test_field_labels_preserve_escaped_selections_and_nested_owners() {
	fields := 'value: 1, @type: 2, nested: Inner{value: 3}'
	content := 'fn f() { _ = Item{${fields}} }'
	body := body_source(content).bodies[0]
	mut labels := []string{}
	for site in semantic.reference_sites(body) {
		if body.reference(site.id).kind != .field { continue }
		labels << content[site.selection.start..site.selection.end]
	}
	assert labels == ['value', '@type', 'nested', 'value']
}
