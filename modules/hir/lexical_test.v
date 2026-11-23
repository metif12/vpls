module hir

import modules.lexer { Identifier }
import modules.parser { EntryPoint }
import modules.vfs { FileId }

fn lexical_source(content string) &Body {
	parsed := EntryPoint.file.source(content) or { panic(err) }
	assert parsed.diagnostics.len == 0, content
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree) or { panic(err) }
	body := source.bodies[0]
	return body
}

fn (l &Body) verify(content string, expected map[string]int) {
	for query, target in expected {
		start := content.index(query) or { panic(query) }
		offset := start + (query.index('(') or { -1 }) + 1
		if target < 0 {
			assert l.definition_at(offset) == none, query
			continue
		}
		link := (l.definition_at(offset) or { panic(query) }).link
		assert link.source.start == offset, query
		assert link.target.selection.start == target, query
		assert link.target.symbol.owner == l.owner
	}
}

fn test_lexical_shadowing_initializers_and_sibling_scopes() {
	content := 'fn f(x int) { before(x)\n' +
		'{ x := init(x)\ninside(x) }\n' +
		'{ sibling(x) }\nafter(x)\nmissing(y)\ny := 1\nlast(y) }'
	parameter := content.index('x int')?
	local := content.index('x :=')?
	y := content.index('y :=')?
	expected := {
		'before(x)':  parameter
		'init(x)':    parameter
		'inside(x)':  local
		'sibling(x)': parameter
		'after(x)':   parameter
		'missing(y)': -1
		'last(y)':    y
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_tuple_bindings_are_simultaneous_and_ignore_discard() {
	content := 'fn f(x int, y int) { { x, y, _ := pair(x, y)\n' +
		'first(x)\nsecond(y)\ndiscard(_) } }'
	x := content.index('x, y, _')?
	y := x + 3
	expected := {
		'pair(x':     content.index('x int')?
		'first(x)':   x
		'second(y)':  y
		'discard(_)': -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_loop_bindings_do_not_leak_or_bind_the_iterable() {
	content := 'fn f(x int) { for x in iterable(x) { inside(x) }\n' +
		'after(x)\nfor i := init(x); test(i); i++ { body(i) }\n' +
		'outside(i) }'
	parameter := content.index('x int')?
	iterator := content.index('for x')? + 4
	index := content.index('i :=')?
	expected := {
		'iterable(x)': parameter
		'inside(x)':   iterator
		'after(x)':    parameter
		'init(x)':     parameter
		'test(i)':     index
		'body(i)':     index
		'outside(i)':  -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_ambiguous_redeclarations_do_not_pick_arbitrary_targets() {
	content := 'fn f(x int) { x := 1\nambiguous(x)\n' +
		'{ x := 2\ninner(x) }\nlast(x) }'
	expected := {
		'ambiguous(x)': -1
		'inner(x)':     content.index('x := 2')?
		'last(x)':      -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_guard_handler_and_ambiguous_capture_boundaries() {
	content := 'fn f(x int, err int) {\n' +
		'if x := next() { guard(x) } else { otherwise(x) }\n' +
		'next() or { handler(err) }\n' +
		'callback := fn [x] (x int) { captured(x) }\n' +
		'items := []int{len: 2, init: x}\n' +
		'after(x) }'
	expected := {
		'guard(x)':     content.index('if x :=')? + 3
		'otherwise(x)': content.index('x int')?
		'handler(err)': -1
		'captured(x)':  -1
		'after(x)':     content.index('x int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_receiver_escaped_names_and_declaration_sites() {
	content := 'fn (self Item) f(@type int) { value := @type\n' +
		'use(self.field)\nnext(@type)\nlast(value) }'
	parameter := content.index('@type int')?
	expected := {
		'use(self':    content.index('self Item')?
		'next(@type)': parameter
		'last(value)': content.index('value :=')?
		'@type int':   parameter
	}
	lexical_source(content).verify(content, expected)
	binding := lexical_source(content)
	field := content.index('field')?
	assert binding.definition_at(field) == none
	assert binding.definition_at(content.index('fn')?) == none
}

fn test_lexical_match_branches_assignments_and_interpolation() {
	content := 'fn f(x int) { match x { 1 { y := x\nfirst(y) }\n' +
		'else { missing(y)\nx += 1\nsecond(x) } }\n' +
		's := "\${x}"\nlast(x) }'
	expected := {
		'first(y)':   content.index('y :=')?
		'missing(y)': -1
		'second(x)':  content.index('x int')?
		'last(x)':    content.index('x int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_local_types_shadow_values_without_leaking_members() {
	content := 'fn f(Item int) { { struct Item { field int }\n' +
		'inside(Item)\nmissing(field) }\noutside(Item) }'
	expected := {
		'inside(Item)':   content.index('struct Item')? + 7
		'missing(field)': -1
		'outside(Item)':  content.index('Item int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_implicit_array_predicates_do_not_capture_outer_it() {
	content := 'fn f(xs []int, it int) {\n' +
		'xs.map(map_use(it))\nxs.filter(filter_use(it))\n' +
		'xs.any(any_use(it))\nxs.all(all_use(it))\n' +
		'xs.@map(escaped(it))\nxs.method(ordinary(it))\nafter(it) }'
	parameter := content.index('it int')?
	expected := {
		'map_use(it)':    -1
		'filter_use(it)': -1
		'any_use(it)':    -1
		'all_use(it)':    -1
		'escaped(it)':    -1
		'ordinary(it)':   parameter
		'after(it)':      parameter
	}
	lexical_source(content).verify(content, expected)
}

fn test_lexical_completion_order_keeps_nested_initializers_separate() {
	content := 'fn f(seed int) {\n' +
		'x := if seed > 0 { x := seed\ninside(x)\nx } else { seed }\n' +
		'after(x)\n{ x := init(x)\nlast(x) } }'
	expected := {
		'inside(x)': content.index('x := seed')?
		'after(x)':  content.index('x := if')?
		'init(x)':   content.index('x := if')?
		'last(x)':   content.index('x := init')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_guard_bindings_are_visible_only_after_initialization_in_success() {
	content := 'fn f(input int, value int) {\n' +
		'if value := fetch(value) { yes(value) } else { no(value) }\n' +
		'after(value) }'
	parameter := content.index('value int')?
	expected := {
		'fetch(value)': parameter
		'yes(value)':   content.index('if value :=')? + 3
		'no(value)':    parameter
		'after(value)': parameter
	}
	lexical_source(content).verify(content, expected)
}

fn test_multi_guard_bindings_and_error_binding_are_branch_local() {
	content := 'fn f(a int, b int, err int) {\n' +
		'if mut a, b := pair(a, b) { first(a)\nsecond(b)\nouter(err) }\n' +
		'else { failure(err)\noriginal(a) }\nafter(err) }'
	expected := {
		'pair(a':       content.index('a int')?
		'first(a)':     content.index('mut a')? + 4
		'second(b)':    content.index('b :=')?
		'outer(err)':   content.index('err int')?
		'failure(err)': -1
		'original(a)':  content.index('a int')?
		'after(err)':   content.index('err int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_guard_initializer_subscopes_are_not_success_subscopes() {
	content := 'fn f(x int) { if x := if true { init(x)\nx } else { x } ' +
		'{ success(x) } else { failure(x) } }'
	expected := {
		'init(x)':    content.index('x int')?
		'success(x)': content.index('if x :=')? + 3
		'failure(x)': content.index('x int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_else_if_can_use_outer_error_without_inheriting_success_bindings() {
	content := 'fn f(x int, err int) { if x := fetch() { first(x) }\n' +
		'else if y := retry(err) { second(y)\nouter(x)\nerror_use(err) }\n' +
		'else { missing(y)\nerror_again(err) }\nlast(err) }'
	expected := {
		'first(x)':         content.index('if x :=')? + 3
		'retry(err)':       -1
		'second(y)':        content.index('if y :=')? + 3
		'outer(x)':         content.index('x int')?
		'error_use(err)':   -1
		'missing(y)':       -1
		'error_again(err)': -1
		'last(err)':        content.index('err int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_or_handlers_shadow_err_without_hiding_unrelated_outer_bindings() {
	content := 'fn f(input int, err int) {\n' +
		'x := fetch(err) or { input_use(input)\nerror_use(err)\n' +
		'next() or { nested(err) }\n0 }\n' +
		'after(err)\nvalue(x) }'
	expected := {
		'fetch(err)':       content.index('err int')?
		'input_use(input)': content.index('input int')?
		'error_use(err)':   -1
		'nested(err)':      -1
		'after(err)':       content.index('err int')?
		'value(x)':         content.index('x :=')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_normal_else_does_not_introduce_an_error_binding() {
	content := 'fn f(err int) { if true { yes(err) } else { no(err) } }'
	expected := {
		'yes(err)': content.index('err int')?
		'no(err)':  content.index('err int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_closures_link_captures_to_outer_declarations_and_isolate_free_names() {
	content := 'fn f(x int, hidden int) {\n' +
		'callback := fn [x] (arg int) { captured(x)\nparameter(arg)\n' +
		'uncaptured(hidden) }\n' +
		'plain := fn () { also_missing(x) }\nafter(x) }'
	expected := {
		'x]':                 content.index('x int')?
		'captured(x)':        content.index('x int')?
		'parameter(arg)':     content.index('arg int')?
		'uncaptured(hidden)': -1
		'also_missing(x)':    -1
		'after(x)':           content.index('x int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_nested_capture_chains_are_transitive_and_respect_visibility() {
	content := 'fn f(x int) {\n' +
		'first := fn [x] () { second := fn [x] () { final(x) } }\n' +
		'early := fn [later] () { unavailable(later) }\n' +
		'later := x\nlast(later) }'
	expected := {
		'final(x)':           content.index('x int')?
		'unavailable(later)': -1
		'last(later)':        content.index('later :=')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_closure_captures_cannot_cross_an_uncaptured_function_boundary() {
	content := 'fn f(x int) {\n' +
		'outer := fn () { inner := fn [x] () { missing(x) } }\n' +
		'after(x) }'
	expected := {
		'x]':         -1
		'missing(x)': -1
		'after(x)':   content.index('x int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_capture_of_an_implicit_error_never_targets_an_outer_err() {
	content := 'fn f(err int) { fetch() or {\n' +
		'closure := fn [err] () { captured(err) }\n0 }\n' +
		'after(err) }'
	expected := {
		'err]':          -1
		'captured(err)': -1
		'after(err)':    content.index('err int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_lambda_parameters_shadow_and_free_names_capture_lexically() {
	content := 'fn f(xs []int, x int, outer int) {\n' +
		'xs.map(|x| inner(x) + captured(outer))\n' +
		'xs.filter((|y| parent(x) + nested(y)))\n' +
		'xs.map(fn [outer] (p int) int { explicit(p)\nreturn outer })\n' +
		'after(x)\nmissing(y) }'
	expected := {
		'inner(x)':        content.index('|x|')? + 1
		'captured(outer)': content.index('outer int')?
		'parent(x)':       content.index('x int')?
		'nested(y)':       content.index('|y|')? + 1
		'explicit(p)':     content.index('p int')?
		'after(x)':        content.index('x int')?
		'missing(y)':      -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_lambda_does_not_reopen_an_outer_anonymous_function_boundary() {
	content := 'fn f(xs []int, x int) {\n' +
		'callback := fn [xs] () { xs.map(|v| local(v) + hidden(x)) } }'
	expected := {
		'local(v)':  content.index('|v|')? + 1
		'hidden(x)': -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_deep_capture_navigation_does_not_use_the_call_stack() {
	depth := 10000
	content := 'fn f(x int) {' + 'call(fn [x] () {'.repeat(depth) +
		'last(x)' + '})'.repeat(depth) + '}'
	bindings := lexical_source(content)
	offset := content.index('last(x)')? + 5
	link := (bindings.definition_at(offset)?).link
	assert link.target.selection.start == content.index('x int')?
}

fn test_lambda_parameters_and_implicit_error_share_their_body_scope() {
	content := 'fn f(err int) {\n' +
		'apply(|p| { p := 0\nduplicate(p) })\n' +
		'if x := fetch() {} else { err := 0\nerror_duplicate(err) }\n' +
		'fetch() or { err := 0\nhandler_duplicate(err)\n0 } }'
	expected := {
		'duplicate(p)':           -1
		'error_duplicate(err)':   -1
		'handler_duplicate(err)': -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_deep_lambdas_capture_outer_variables_without_recursive_lookup() {
	content := 'fn f(seed int) { callback := ' +
		'|value| '.repeat(10000) + 'seed }'
	bindings := lexical_source(content)
	link := (bindings.definition_at(content.last_index('seed')?)?).link
	assert link.target.selection.start == content.index('seed int')?
}

fn test_receiver_and_escaped_capture_names_keep_original_targets() {
	content := 'fn (self Item) f(@type int) {\n' +
		'cb := fn [mut self, @type] () { use(self)\nnext(@type) } }'
	expected := {
		'use(self)':   content.index('self Item')?
		'next(@type)': content.index('@type int')?
		'@type]':      content.index('@type int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_escaped_discard_names_do_not_create_local_targets() {
	content := 'fn f() { @_ := 1\nuse(@_) }'
	expected := {
		'@_ :=':   -1
		'use(@_)': -1
	}
	lexical_source(content).verify(content, expected)
}

fn test_sibling_scope_index_keeps_guards_and_implicit_bindings_separate() {
	content := 'fn f(err int) { if err := fetch() { success(err) }\n' +
		'else { failure(err) }\n' +
		'if value := fetch() { err := value\ninner(err) }\n' +
		'else { other(err) }\nafter(err) }'
	expected := {
		'success(err)': content.index('if err :=')? + 3
		'failure(err)': -1
		'inner(err)':   content.index('err := value')?
		'other(err)':   -1
		'after(err)':   content.index('err int')?
	}
	lexical_source(content).verify(content, expected)
}

fn test_many_sibling_captures_query_in_both_source_directions() {
	content := 'fn f(value int) {' +
		'{ copy := value\ncall(fn [value] () { use(value) }) }'.repeat(5000) +
		'after(value) }'
	lexical := lexical_source(content)
	points := [
		content.last_index('use(value)')? + 4,
		content.index('use(value)')? + 4,
		content.index('after(value)')? + 6,
	]
	for point in points {
		link := (lexical.definition_at(point)?).link
		assert link.target.selection.start == content.index('value int')?
	}
}

fn test_lexical_index_belongs_to_the_immutable_body() {
	content := 'fn f(value int) { inner := fn [value] () { use(value) } }'
	before := lexical_source(content)
	point := content.last_index('value')?
	expected := before.definition_at(point)?
	changed := lexical_source(content.replace('use(value)', 'use(missing)'))
	assert voidptr(changed) != voidptr(before)
	assert changed.definition_at(point) == none
	assert before.definition_at(point)? == expected
}

fn test_rename_simulation_preserves_cached_names_and_capture_targets() {
	content := 'fn f(seed int, occupied int) {
' +
		'inner := fn [seed] () { use(seed) }
use(seed) }'
	lexical := lexical_source(content)
	body := lexical
	selection := content.index('seed int')?
	declaration := body.local_sites.at(selection)?
	rename := LocalRename.new(LocalSource{body, declaration.id})!
	before := body.locals.clone()
	point := content.index('use(seed)')? + 4
	target := lexical.definition_at(point)?
	rename.check(Identifier.new('renamed')!)!
	if _ := rename.check(Identifier.new('occupied')!) {
		assert false
	}
	gc_collect()
	assert body.locals == before
	assert lexical.definition_at(point)? == target
	rename.check(Identifier.new('another')!)!
}
