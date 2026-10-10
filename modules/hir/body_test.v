module hir

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.vfs { FileId }

fn body_source(content string) FileSource {
	parsed := Parse.file(Lexed.new(content)) or { panic(err) }
	assert parsed.diagnostics.len == 0, content
	mut registry := Registry.new(FileId(1))
	return registry.source(parsed.tree) or { panic(err) }
}

fn test_member_edges_and_temporary_results_keep_typed_reference_handles() {
	content := 'fn f() { api.Color.red\napi.Item{value: 1}\n' +
		'__offsetof(api.Item, value) }'
	source := body_source(content).bodies[0]
	body := source.body
	mut results := ReferenceMap.new[Span](body)
	for site in source.references {
		assert results.get(site.id) == none
		results.set(site.id, site.selection)
		assert results.get(site.id)? == site.selection
	}
	for site in source.references {
		receiver := body.reference(site.id).receiver or { continue }
		assert results.get(receiver.reference)?.start < site.selection.start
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
		assert *body.body == *after.bodies[index].body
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
	assert *first.body == *second.body
	assert first.references != second.references
	assert first.locals != second.locals
	assert before.index.surface.items == after.index.surface.items
	names := ['s', 'x', 'y']
	kinds := [LocalKind.receiver, .parameter, .variable]
	assert first.body.locals.map(it.name) == names
	assert first.body.locals.map(it.kind) == kinds
	expected := ['Item', 'int', 'x', 'use', 's', 'y']
	assert first.body.references.map(it.name) == expected
	assert first.body.locals[2].visible == 3
	for site in first.locals {
		selection := first.selection(site.id)?
		assert selection == site.selection
		assert content[selection.start..selection.end] ==
			first.body.local(site.id).name
	}
}

fn test_body_scopes_and_qualified_references_keep_distinct_origins() {
	content := 'fn f(x int) { if x > 0 { y := x\nuse(y) }\n' +
		'use(x.field, Foo{field: x}) }'
	source := body_source(content).bodies[0]
	body := source.body
	assert body.scopes.len == 2
	root := body.locals[0].scope
	inner := body.locals[1].scope
	assert body.contains(root, inner)
	assert !body.contains(inner, root)
	names := [
		'int',
		'x',
		'x',
		'use',
		'y',
		'use',
		'x',
		'field',
		'Foo',
		'field',
		'x',
	]
	receiver := body.references[7].receiver?
	assert body.reference(receiver.reference).name == 'x'
	assert body.references[8].kind == .type_name
	assert body.references.map(it.name) == names
	for site in source.references {
		assert NameSite.at(source.references, site.selection.start)? == site
		assert NameSite.at(source.references, site.selection.end) == none
	}
	assert NameSite.at(source.references, -1) == none
	assert NameSite.at(source.locals, content.len) == none
}

fn test_body_ids_and_initializers_keep_function_ownership() {
	content := 'fn first(a int) { x := if a > 0 { y := a\ny } else { a } }\n' +
		'fn second(a int) { z := a }'
	source := body_source(content)
	assert source.bodies.len == 2
	assert source.bodies[0].owner == source.index.ids[0]
	assert source.bodies[1].owner == source.index.ids[1]
	first := source.bodies[0]
	assert first.body.locals.map(it.name) == ['a', 'y', 'x']
	assert first.locals.map(first.body.local(it.id).name) == ['a', 'x', 'y']
	assert source.bodies[1].body.locals.map(it.name) == ['a', 'z']
}

fn test_body_lowering_uses_an_explicit_stack() {
	depth := 20000
	content := 'fn f(x int) {' + '{'.repeat(depth) + 'use(x)' +
		'}'.repeat(depth) + '}'
	source := body_source(content).bodies[0]
	assert source.body.scopes.len == depth + 1
	assert source.body.locals.len == 1
	assert source.body.references.map(it.name) == ['int', 'use', 'x']
	outer := source.body.locals[0].scope
	inner := source.body.references[2].scope
	assert source.body.contains(outer, inner)
}

fn test_body_lowering_recovers_without_inventing_member_bindings() {
	cases := [
		'fn f(x int) { obj.field := x\nuse(obj) }',
		'fn f(x int) { values[0] := x\nuse(values) }',
		'fn f(x int) { mut broken\nuse(x) }',
		'fn f(x int) { y := ',
	]
	for content in cases {
		parsed := Parse.file(Lexed.new(content))!
		mut registry := Registry.new(FileId(1))
		source := registry.source(parsed.tree)!
		body := source.bodies[0].body
		assert body.locals.all(it.name !in ['obj', 'values'])
		assert body.locals[0].name == 'x'
	}
}

fn test_body_sparse_origins_keep_implicit_and_capture_bindings_distinct() {
	content := 'fn f(x int) { if value := get(x) {\n' +
		'cb := fn [value] (p int) { use(value, p) }\n' +
		'} else { failure(err) } }'
	source := body_source(content).bodies[0]
	body := source.body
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
		present := source.selection(id) != none
		assert present == expected_origins[body.local(id).kind]
	}
	captures := ids.filter(body.local(it).kind == .capture)
	implicit := ids.filter(body.local(it).kind == .implicit)
	assert captures.len == 1
	assert implicit.len == 1
	reference := body.captures.get(captures[0])?
	assert body.reference(reference).name == body.local(captures[0]).name
	assert body.local(implicit[0]).name == 'err'
}

fn test_guard_and_closure_body_facts_ignore_trivia() {
	content := 'fn f(x int) { if value := get(x) {\n' +
		'cb := fn [value] (p int) { use(value, p) } } }'
	before := body_source(content).bodies[0]
	changed := '// 中😀\n' + content.replace('get(x)', 'get( /* 中 */ x)')
	after := body_source(changed).bodies[0]
	assert *before.body == *after.body
	assert before.locals != after.locals
	assert before.references != after.references
}

fn test_scope_indexing_preserves_guard_initializers_as_siblings() {
	content := 'fn f(x int) { if value := if true { x } else { x }\n' +
		'{ use(value) } else { use(x) } }'
	body := body_source(content).bodies[0].body
	guard := body.locals.filter(it.kind == .guard)[0]
	init := body.references[1]
	assert init.name == 'x'
	assert !body.contains(guard.scope, init.scope)
	assert body.contains(body.locals[0].scope, init.scope)
}

fn test_binding_recovery_never_declares_members_as_guard_variables() {
	content := 'fn f(object int) { if object.field := next() { use(object) } }'
	source := body_source(content).bodies[0]
	assert source.body.locals.filter(it.kind == .guard).len == 0
}

fn test_body_type_and_value_paths_keep_trivia_out_of_semantics() {
	content := 'import lib as api\nfn f[T](x T) {\n' +
		'a := api.Item[T]{}\ncb := fn (p api.Item) T { return x as T } }'
	before := body_source(content).bodies[0]
	changed := '// 中😀\n' + content.replace('api.', 'api. /* 中 */ ')
	after := body_source(changed).bodies[0]
	assert *before.body == *after.body
	assert before.references != after.references
	assert before.locals != after.locals
	kinds := before.body.locals.map(it.kind)
	assert kinds.contains(.type_parameter)
	names := before.body.references.filter(it.kind == .type_name)
	assert names.filter(it.name == 'Item' && it.receiver != none).len == 2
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
		assert *region.body == *after.bodies[slot].body
		assert region.range != after.bodies[slot].range
		assert region.references != after.bodies[slot].references
	}
	assert before.bodies[0].range.end <= before.bodies[1].range.start
	assert before.bodies[1].range.end <= before.bodies[2].range.start
}

fn test_array_index_shadowing_selects_each_actual_implicit_binding() {
	content := 'fn f(index int) {\n' +
		'a := [][]int{len: index, init: []int{len: index, init: index}} }'
	region := body_source(content).bodies[0]
	body := region.body
	mut uses := []ReferenceId{}
	for site in region.references {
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
	assert body.visibility(locals[0], uses[0]) == .visible
	assert body.visibility(locals[1], uses[0]) == .hidden
	assert body.visibility(locals[1], uses[1]) == .visible
	assert body.visibility(locals[2], uses[1]) == .hidden
	assert body.visibility(locals[2], uses[2]) == .visible
	assert region.selection(locals[1]) == none
	assert region.selection(locals[2]) == none
}

fn test_concurrent_regions_keep_semantics_separate_from_trivia() {
	content := 'fn f(input chan int, state int) { lock state { select {\n' +
		'value := <-input { asm amd64 { ; =r (value)\n; r (state)\n} }\n' +
		'else { fallback(state) } } } }'
	before := body_source(content).bodies[0]
	changed := '// 中😀\n' + content.replace('<-input', '<- /* 中 */ input')
	after := body_source(changed).bodies[0]
	assert *before.body == *after.body
	assert before.references != after.references
	assert before.locals != after.locals
	kinds := before.body.locals.map(it.kind)
	assert kinds == [LocalKind.parameter, .parameter, .receive]
}

fn test_select_headers_and_bodies_have_distinct_scope_ownership() {
	content := 'fn f(value chan int) { select {\n' +
		'value := <-value { use(value) }\nelse { use(value) } } }'
	source := body_source(content).bodies[0]
	body := source.body
	mut ids := []LocalId{}
	for id in body.declarations() {
		ids << id
	}
	uses := source.references.filter(body.reference(it.id).name == 'value')
	assert ids.len == 2
	assert uses.len == 3
	assert body.local(ids[1]).kind == .receive
	assert body.visibility(ids[1], uses[0].id) == .hidden
	assert body.visibility(ids[1], uses[1].id) == .visible
	assert body.visibility(ids[1], uses[2].id) == .hidden
	assert body.visibility(ids[0], uses[0].id) == .visible
	assert body.visibility(ids[0], uses[2].id) == .visible
}

fn test_local_type_edges_keep_signature_origins_separate() {
	content := 'struct Record[T] { value T }\n' +
		'fn (self Record[int]) f(input &Record[int], array []Record[int]) {\n' +
		'local := Record[int]{}\ncb := fn [local] () { local.value } }'
	source := body_source(content).bodies[0]
	body := source.body
	mut names := []string{}
	for id in body.declarations() {
		origin := body.types.get(id) or { continue }
		assert body.local(id).precedes(origin.reference) == false
		assert body.reference(origin.reference).name == 'Record'
		names << body.local(id).name
	}
	assert names == ['self', 'input', 'array', 'local']
	for site in source.references {
		assert body.reference(site.id).kind != .signature_type
	}
	mut count := 0
	for id in body.uses() {
		assert body.reference(id) == body.references[count]
		count++
	}
	assert count == body.references.len
}

fn test_expression_origins_preserve_projections_and_trivia_independence() {
	content := 'fn f(input Row) { copied := input\n' +
		'constructed := &(Row{})\ncalled := api.make()\n' +
		'((called)).leaf.value }'
	before := body_source(content).bodies[0]
	after := body_source(content.replace('.', ' /*中😀*/ .')).bodies[0]
	assert *before.body == *after.body
	assert before.references != after.references
	body := before.body
	mut uses := map[string][]ValueUse{}
	for id in body.declarations() {
		origin := body.types.get(id) or { continue }
		projections := body.projections[origin.start..origin.end]
		uses[body.local(id).name] = projections
		assert !body.local(id).precedes(origin.reference)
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
		body := body_source(content).bodies[0].body
		local := LocalId{body.locals.len - 1}
		origin := body.types.get(local)?
		actual := body.projections[origin.start..origin.end]
		assert actual == projections, expression
	}
	for expression in ['!input', '-input', '~input', 'input++'] {
		content := 'fn f(input Row) { value := ${expression} }'
		body := body_source(content).bodies[0].body
		local := LocalId{body.locals.len - 1}
		assert body.types.get(local) == none, expression
	}
}
