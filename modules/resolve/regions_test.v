module resolve

import modules.testkit.semantic { BindingModel }

fn test_declaration_values_share_module_resolution_and_closure_rules() {
	library := 'pub fn make() int { return 1 }\npub struct Item {}'
	content := 'import lib as api\n' +
		'const callback = fn (p api.Item) api.Item { return p }\n' +
		'const answer = api.make()\n' +
		'__global ( value int = answer\n cb = fn () { use(value) } )\n' +
		'struct Box { field int = api.make() }'
	bindings := BindingModel.read(content, library)!
	expected := {
		'Item)':    library.index('Item')?
		'Item {':   library.index('Item')?
		'p }':      content.index('p api')?
		'make()\n': library.index('make()')?
		'answer\n': content.index('answer =')?
		'value)':   content.index('value int')?
		'make() }': library.index('make()')?
	}
	bindings.expect(expected)
	assert bindings.semantics.bodies.len == 5
	local := bindings.definition_at(content.index('p }')?)?
	owner := local.target.symbol.owner
	assert bindings.semantics.index.item(owner)?.names == ['callback']
}

fn test_field_initializer_generics_keep_their_actual_declaration_owner() {
	content := 'struct Box[T] {\n' +
		'field T = make[T]()\n' +
		'callback fn(T) T = fn (p T) T { return p }\n' +
		'nested struct { value T = make[T]() } }'
	bindings := BindingModel.read(content, '')!
	generic := content.index('[T]')? + 1
	expected := {
		'T]()\n': generic
		'T) T {': generic
		'T {':    generic
		'p }':    content.index('p T')?
		'T]() }': generic
	}
	bindings.expect(expected)
	link := bindings.definition_at(content.index('T]()\n')?)?
	owner := link.target.symbol.owner
	assert bindings.semantics.index.item(owner)?.names == ['Box']
	assert link.target.range.start == 0
}

fn test_initializer_roots_do_not_share_local_or_capture_bindings() {
	content := 'const first = fn (value int) { use(value) }\n' +
		'const second = fn () { use(value) }\n' +
		'const third = fn [first] () { use(first) }\n' +
		'fn f() { use(value) }'
	bindings := BindingModel.read(content, '')!
	expected := {
		'value) }\nconst second': content.index('value int')?
		'value) }\nconst third':  -1
		'first) }':               -1
		'value) }':               content.index('value int')?
	}
	bindings.expect(expected)
	assert bindings.definition_at(content.last_index('value)')?) == none
}

fn test_local_aggregate_types_inherit_static_but_not_value_environments() {
	content := 'struct Item {}\nfn f[T](value int) {\n' +
		'struct Local[U] { field map[T]U\n' +
		'nested struct { inner T }\n' +
		'callback fn(Item) U\n default int = value }\n' +
		'use(Local{})\nuse(U)\nuse(field)\n' +
		'x := struct { item T }{item: value} }'
	bindings := BindingModel.read(content, '')!
	outer := content.index('[T]')? + 1
	inner := content.index('[U]')? + 1
	expected := {
		'T]U':     outer
		'U\n':     inner
		'T }':     outer
		'Item)':   content.index('Item {}')?
		'U\n def': inner
		'value }': -1
		'Local{}': content.index('Local[U]')?
		'U)':      -1
		'field)':  -1
		'T }{':    outer
		'value}':  content.index('value int')?
	}
	bindings.expect(expected)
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
	content := 'struct Item {}\nfn f[T]() {\n' +
		'union Local[U] { inner U\n outer T\n item Item }\nuse(U) }'
	bindings := BindingModel.read(content, '')!
	expected := {
		'U\n':    content.index('[U]')? + 1
		'T\n':    content.index('[T]')? + 1
		'Item }': content.index('Item {}')?
		'U)':     -1
	}
	bindings.expect(expected)
}

fn test_array_dimensions_and_elements_have_separate_implicit_scopes() {
	content := 'const index = 42\nfn f(index int, size int) {\n' +
		'a := []int{init: index, len: index, cap: size}\n' +
		'b := [index]int{init: index}\n' +
		'after(index) }'
	bindings := BindingModel.read(content, '')!
	outer := content.index('index int')?
	expected := {
		'index, len': -1
		'index, cap': outer
		'size}':      content.index('size int')?
		'index]int':  outer
		'index}\n':   -1
		'index) }':   outer
	}
	bindings.expect(expected)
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
