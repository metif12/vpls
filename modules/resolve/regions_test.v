module resolve

import modules.testkit.semantic
import modules.project { Module }
import modules.hir { Region, Registry }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn bound_regions(content string, library string) (SourceBindings, Region) {
	parsed := EntryPoint.file.source(content) or { panic(err) }
	assert parsed.diagnostics.len == 0, content
	dependency := EntryPoint.file.source(library) or { panic(err) }
	mut app := Registry{ file: FileId(1) }
	mut lib := Registry{ file: FileId(2) }
	source := app.source(parsed.tree) or { panic(err) }
	imported := lib.source(dependency.tree) or { panic(err) }
	inputs := [
		Module[&hir.Index]{'app', [source.index]},
		Module[&hir.Index]{'lib', [imported.index]},
	]
	world := World.new(inputs, none) or { panic(err) }
	return world.bind_source(source) or { panic(err) }, source
}

fn (b SourceBindings) check_regions(content string, expected map[string]int) {
	for query, target in expected {
		point := content.index(query) or { panic(query) }
		link := b.definition_at(point) or {
			assert target < 0, query
			continue
		}
		assert link.source.start == point, query
		assert link.target.selection.start == target, query
	}
}

fn test_declaration_values_share_module_resolution_and_closure_rules() {
	library := 'pub fn make() int { return 1 }\npub struct Item {}'
	content := 'import lib as api\n' +
		'const callback = fn (p api.Item) api.Item { return p }\n' +
		'const answer = api.make()\n' +
		'__global ( value int = answer\n cb = fn () { use(value) } )\n' +
		'struct Box { field int = api.make() }'
	bindings, source := bound_regions(content, library)
	expected := {
		'Item)':    library.index('Item')?
		'Item {':   library.index('Item')?
		'p }':      content.index('p api')?
		'make()\n': library.index('make()')?
		'answer\n': content.index('answer =')?
		'value)':   content.index('value int')?
		'make() }': library.index('make()')?
	}
	bindings.check_regions(content, expected)
	assert source.bodies.len == 5
	local := bindings.definition_at(content.index('p }')?)?
	assert source.index.item(local.target.symbol.owner)?.names == ['callback']
}

fn test_field_initializer_generics_keep_their_actual_declaration_owner() {
	content := 'struct Box[T] {\n' +
		'field T = make[T]()\n' +
		'callback fn(T) T = fn (p T) T { return p }\n' +
		'nested struct { value T = make[T]() } }'
	bindings, source := bound_regions(content, '')
	generic := content.index('[T]')? + 1
	expected := {
		'T]()\n': generic
		'T) T {': generic
		'T {':    generic
		'p }':    content.index('p T')?
		'T]() }': generic
	}
	bindings.check_regions(content, expected)
	link := bindings.definition_at(content.index('T]()\n')?)?
	assert source.index.item(link.target.symbol.owner)?.names == ['Box']
	assert link.target.range.start == 0
}

fn test_initializer_roots_do_not_share_local_or_capture_bindings() {
	content := 'const first = fn (value int) { use(value) }\n' +
		'const second = fn () { use(value) }\n' +
		'const third = fn [first] () { use(first) }\n' +
		'fn f() { use(value) }'
	bindings, _ := bound_regions(content, '')
	expected := {
		'value) }\nconst second': content.index('value int')?
		'value) }\nconst third':  -1
		'first) }':               -1
		'value) }':               content.index('value int')?
	}
	bindings.check_regions(content, expected)
	assert bindings.definition_at(content.last_index('value)')?) == none
}

fn test_local_aggregate_types_inherit_static_but_not_value_environments() {
	content := 'struct Item {}\nfn f[T](value int) {\n' +
		'struct Local[U] { field map[T]U\n' +
		'nested struct { inner T }\n' +
		'callback fn(Item) U\n default int = value }\n' +
		'use(Local{})\nuse(U)\nuse(field)\n' +
		'x := struct { item T }{item: value} }'
	bindings, _ := bound_regions(content, '')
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
	bindings.check_regions(content, expected)
}

fn test_anonymous_aggregate_initializer_is_lowered_once() {
	content := 'struct Item {}\nconst value = struct {\n' +
		'field Item = make()\n nested struct { inner Item = make() }\n' +
		'}{field: Item{}}'
	bindings, source := bound_regions(content, '')
	assert source.bodies.len == 1
	mut points := map[int]bool{}
	for site in semantic.reference_sites(source.bodies[0]) {
		assert site.selection.start !in points
		points[site.selection.start] = true
	}
	expected := {
		'Item = make()\n': content.index('Item {}')?
		'Item = make() }': content.index('Item {}')?
		'Item{}}':         content.index('Item {}')?
	}
	bindings.check_regions(content, expected)
}

fn test_local_union_annotations_inherit_only_their_generic_environment() {
	content := 'struct Item {}\nfn f[T]() {\n' +
		'union Local[U] { inner U\n outer T\n item Item }\nuse(U) }'
	bindings, _ := bound_regions(content, '')
	expected := {
		'U\n':    content.index('[U]')? + 1
		'T\n':    content.index('[T]')? + 1
		'Item }': content.index('Item {}')?
		'U)':     -1
	}
	bindings.check_regions(content, expected)
}

fn test_array_dimensions_and_elements_have_separate_implicit_scopes() {
	content := 'const index = 42\nfn f(index int, size int) {\n' +
		'a := []int{init: index, len: index, cap: size}\n' +
		'b := [index]int{init: index}\n' +
		'after(index) }'
	bindings, _ := bound_regions(content, '')
	outer := content.index('index int')?
	expected := {
		'index, len': -1
		'index, cap': outer
		'size}':      content.index('size int')?
		'index]int':  outer
		'index}\n':   -1
		'index) }':   outer
	}
	bindings.check_regions(content, expected)
}

fn test_nested_arrays_and_closure_captures_preserve_implicit_index() {
	content := 'fn f(index int) {\n' +
		'a := [][]int{len: index, init: []int{len: index, init: index}}\n' +
		'b := []int{len: index, init: call(fn [index] () { use(index) })}\n' +
		'after(index) }'
	bindings, source := bound_regions(content, '')
	body := source.bodies[0]
	implicit := body.locals.filter(it.kind == .implicit)
	assert implicit.len == 3
	for site in semantic.reference_sites(body) {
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
	bindings.check_regions(content, expected)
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
	bindings, _ := bound_regions(content, '')
	link := bindings.definition_at(content.index('T}')?)?
	assert link.target.selection.start == content.index('[T]')? + 1
	assert bindings.definition_at(content.last_index('index')?) == none
}
