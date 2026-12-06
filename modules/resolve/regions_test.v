module resolve

import modules.testkit.semantic { BindingModel }

fn test_declaration_values_share_module_resolution_and_closure_rules() {
	library := 'pub fn «=»make() int { return 1 }\n' +
		'pub struct «=»Item {}'
	source := 'import lib as api\n' +
		'const callback = fn («=»p api.«»Item) api.«»Item { return «»p }\n' +
		'const «=»answer = api.«»make()\n' +
		'__global ( «=»value int = «»answer\n' +
		' cb = fn () { use(«»value) } )\n' +
		'struct Box { field int = api.«»make() }'
	bindings := BindingModel.read(source, library)!
	content := bindings.content
	assert bindings.semantics.bodies.len == 5
	local := bindings.definition_at(content.index('p }')?)?
	owner := local.target.symbol.owner
	assert bindings.semantics.index.item(owner)?.names == ['callback']
}

fn test_field_initializer_generics_keep_their_actual_declaration_owner() {
	source := 'struct Box[«=»T] {\n' +
		'field T = make[«»T]()\n' +
		'callback fn(T) T = fn («=»p «»T) «»T { return «»p }\n' +
		'nested struct { value T = make[«»T]() } }'
	bindings := BindingModel.read(source, '')!
	content := bindings.content
	link := bindings.definition_at(content.index('T]()\n')?)?
	owner := link.target.symbol.owner
	assert bindings.semantics.index.item(owner)?.names == ['Box']
	assert link.target.range.start == 0
}

fn test_initializer_roots_do_not_share_local_or_capture_bindings() {
	source := 'const first = fn («=»value int) { use(«»value) }\n' +
		'const second = fn () { use(«?»value) }\n' +
		'const third = fn [first] () { use(«?»first) }\n' +
		'fn f() { use(value) }'
	bindings := BindingModel.read(source, '')!
	content := bindings.content
	assert bindings.definition_at(content.last_index('value)')?) == none
}

fn test_local_aggregate_types_inherit_static_but_not_value_environments() {
	source := 'struct «=»Item {}\n' +
		'fn f[«=»T](«=»value int) {\n' +
		'struct «=»Local[«=»U] { field map[«»T]«»U\n' +
		'nested struct { inner «»T }\n' +
		'callback fn(«»Item) «»U\n default int = «?»value }\n' +
		'use(«»Local{})\nuse(«?»U)\nuse(«?»field)\n' +
		'x := struct { item «»T }{item: «»value} }'
	BindingModel.read(source, '')!
}

fn test_anonymous_aggregate_initializer_is_lowered_once() {
	content := 'struct Item {}\nconst value = struct {\n' +
		'field Item = make()\n nested struct { inner Item = make() }\n' +
		'}{field: Item{}}'
	bindings := BindingModel.read(content, '')!
	assert bindings.semantics.bodies.len == 1
	mut points := map[int]bool{}
	for site in bindings.semantics.bodies[0].reference_sites.ordered {
		assert site.selection.start !in points
		points[site.selection.start] = true
	}
	expected := {
		'Item = make()\n': content.index('Item {}')?
		'Item = make() }': content.index('Item {}')?
		'Item{}}':         content.index('Item {}')?
	}
	bindings.expect(expected)
}

fn test_local_union_annotations_inherit_only_their_generic_environment() {
	source := 'struct «=»Item {}\n' +
		'fn f[«=»T]() {\n' +
		'union Local[«=»U] { inner «»U\n outer «»T\n' +
		' item «»Item }\n' +
		'use(«?»U) }'
	BindingModel.read(source, '')!
}

fn test_array_dimensions_and_elements_have_separate_implicit_scopes() {
	source := 'const index = 42\n' +
		'fn f(«=»index int, «=»size int) {\n' +
		'a := []int{init: «?»index, len: «»index, cap: «»size}\n' +
		'b := [«»index]int{init: «?»index}\n' +
		'after(«»index) }'
	BindingModel.read(source, '')!
}

fn test_nested_arrays_and_closure_captures_preserve_implicit_index() {
	content := 'fn f(index int) {\n' +
		'a := [][]int{len: index, init: []int{len: index, init: index}}\n' +
		'b := []int{len: index, init: call(fn [index] () { use(index) })}\n' +
		'after(index) }'
	bindings := BindingModel.read(content, '')!
	body := bindings.semantics.bodies[0]
	implicit := body.locals.filter(it.kind == .implicit)
	assert implicit.len == 3
	for site in body.reference_sites.ordered {
		if body.reference(site.id).name != 'index' {
			continue
		}
		assert body.resolve(site.id) != none
	}
	expected := {
		'index, init: []': content.index('index int')?
		'index, init: i':  -1
		'index}}':         -1
		'index]':          -1
		'index) })':       -1
		'index) }':        -1
	}
	bindings.expect(expected)
	last := bindings.definition_at(content.last_index('index)')?)?
	assert last.target.selection.start == content.index('index int')?
}

fn test_aggregate_and_array_lowering_remain_iterative() {
	depth := 10000
	content := 'struct Item {}\nfn f[T](size int) {\n' +
		'x := struct {' + 'field struct {'.repeat(depth) +
		'value T' + '}'.repeat(depth) + '}{}\n' +
		'a := ' + '[]int{len: size, init: '.repeat(depth) +
		'index' + '}'.repeat(depth) + ' }'
	bindings := BindingModel.read(content, '')!
	link := bindings.definition_at(content.index('T}')?)?
	assert link.target.selection.start == content.index('[T]')? + 1
	assert bindings.definition_at(content.last_index('index')?) == none
}
