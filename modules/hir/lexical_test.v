module hir

import modules.testkit.semantic { BodyModel }
import modules.lexer { Identifier }

fn test_lexical_shadowing_initializers_and_sibling_scopes() {
	source := 'fn f(«=»x int) { before(«»x)\n{ «=inner»x := init(«»x)\n' +
		'inside(«inner»x) }\n' +
		'{ sibling(«»x) }\n' +
		'after(«»x)\nmissing(«?»y)\n«=»y := 1\nlast(«»y) }'
	BodyModel.bindings(source)!
}

fn test_lexical_tuple_bindings_are_simultaneous_and_ignore_discard() {
	header := 'fn f(«=outer»x int, y int) { '
	source := header + '{ «=»x, «=»y, _ := pair(«outer»x, y)\n' +
		'first(«»x)\nsecond(«»y)\ndiscard(«?»_) } }'
	BodyModel.bindings(source)!
}

fn test_lexical_loop_bindings_do_not_leak_or_bind_the_iterable() {
	header := 'fn f(«=»x int) { for «=iterator»x in iterable(«»x) '
	source := header + '{ inside(«iterator»x) }\n' +
		'after(«»x)\n' +
		'for «=»i := init(«»x); test(«»i); i++ { body(«»i) }\n' +
		'outside(«?»i) }'
	BodyModel.bindings(source)!
}

fn test_lexical_ambiguous_redeclarations_do_not_pick_arbitrary_targets() {
	source := 'fn f(x int) { x := 1\nambiguous(«?»x)\n{ «=»x := 2\n' +
		'inner(«»x) }\n' +
		'last(«?»x) }'
	BodyModel.bindings(source)!
}

fn test_lexical_guard_handler_and_ambiguous_capture_boundaries() {
	source := 'fn f(«=»x int, err int) {\n' +
		'if «=guard»x := next() { guard(«guard»x) } else { otherwise(«»x) }\n' +
		'next() or { handler(«?»err) }\n' +
		'callback := fn [x] (x int) { captured(«?»x) }\n' +
		'items := []int{len: 2, init: x}\n' +
		'after(«»x) }'
	BodyModel.bindings(source)!
}

fn test_lexical_receiver_escaped_names_and_declaration_sites() {
	header := '«?»fn («=»self Item) f(«=@type»«»@type int) {'
	source := header + ' «=»value := @type\n' +
		'use(«»self.«?»field)\nnext(«»@type)\nlast(«»value) }'
	BodyModel.bindings(source)!
}

fn test_lexical_match_branches_assignments_and_interpolation() {
	source := 'fn f(«=»x int) { match x { 1 { «=»y := x\nfirst(«»y) }\n' +
		'else { missing(«?»y)\nx += 1\nsecond(«»x) } }\n' +
		's := "\${x}"\nlast(«»x) }'
	BodyModel.bindings(source)!
}

fn test_lexical_local_types_shadow_values_without_leaking_members() {
	source := 'fn f(«=»Item int) { { struct «=inner»Item { field int }\n' +
		'inside(«inner»Item)\nmissing(«?»field) }\n' +
		'outside(«»Item) }'
	BodyModel.bindings(source)!
}

fn test_lexical_implicit_array_predicates_do_not_capture_outer_it() {
	source := 'fn f(xs []int, «=»it int) {\n' +
		'xs.map(map_use(«?»it))\nxs.filter(filter_use(«?»it))\n' +
		'xs.any(any_use(«?»it))\nxs.all(all_use(«?»it))\n' +
		'xs.@map(escaped(«?»it))\nxs.method(ordinary(«»it))\n' +
		'after(«»it) }'
	BodyModel.bindings(source)!
}

fn test_lexical_completion_order_keeps_nested_initializers_separate() {
	source := 'fn f(seed int) {\n' +
		'«=»x := if seed > 0 { «=x2»x := seed\ninside(«x2»x)\n' +
		'x } else { seed }\n' +
		'after(«»x)\n{ «=x3»x := init(«»x)\nlast(«x3»x) } }'
	BodyModel.bindings(source)!
}

fn test_guard_bindings_are_visible_only_after_initialization_in_success() {
	source := 'fn f(input int, «=»value int) {\n' +
		'if «=value2»value := fetch(«»value) { yes(«value2»value) } else ' +
		'{ no(«»value) }\n' +
		'after(«»value) }'
	BodyModel.bindings(source)!
}

fn test_multi_guard_bindings_and_error_binding_are_branch_local() {
	source := 'fn f(«=»a int, b int, «=»err int) {\n' +
		'if mut «=a2»a, «=»b := pair(«»a, b) { first(«a2»a)\n' +
		'second(«»b)\nouter(«»err) }\n' +
		'else { failure(«?»err)\noriginal(«»a) }\n' +
		'after(«»err) }'
	BodyModel.bindings(source)!
}

fn test_guard_initializer_subscopes_are_not_success_subscopes() {
	source := 'fn f(«=»x int) { if «=x2»x := if true { init(«»x)\n' +
		'x } else { x } { success(«x2»x) } else { failure(«»x) } }'
	BodyModel.bindings(source)!
}

fn test_else_if_can_use_outer_error_without_inheriting_success_bindings() {
	source := 'fn f(«=»x int, «=»err int) { if «=x2»x := fetch() { ' +
		'first(«x2»x) }\n' +
		'else if «=»y := retry(«?»err) { second(«»y)\nouter(«»x)\n' +
		'error_use(«?»err) }\n' +
		'else { missing(«?»y)\nerror_again(«?»err) }\n' +
		'last(«»err) }'
	BodyModel.bindings(source)!
}

fn test_or_handlers_shadow_err_without_hiding_unrelated_outer_bindings() {
	source := 'fn f(«=»input int, «=»err int) {\n' +
		'«=»x := fetch(«»err) or { input_use(«»input)\n' +
		'error_use(«?»err)\nnext() or { nested(«?»err) }\n' +
		'0 }\n' +
		'after(«»err)\nvalue(«»x) }'
	BodyModel.bindings(source)!
}

fn test_normal_else_does_not_introduce_an_error_binding() {
	source := 'fn f(«=»err int) { if true { yes(«»err) } else { no(«»err) } }'
	BodyModel.bindings(source)!
}

fn test_closures_link_captures_to_outer_declarations_and_isolate_free_names() {
	source := 'fn f(«=»x int, hidden int) {\n' +
		'callback := fn [«»x] («=»arg int) { captured(«»x)\n' +
		'parameter(«»arg)\nuncaptured(«?»hidden) }\n' +
		'plain := fn () { also_missing(«?»x) }\n' +
		'after(«»x) }'
	BodyModel.bindings(source)!
}

fn test_nested_capture_chains_are_transitive_and_respect_visibility() {
	source := 'fn f(«=»x int) {\n' +
		'first := fn [x] () { second := fn [x] () { final(«»x) } }\n' +
		'early := fn [later] () { unavailable(«?»later) }\n' +
		'«=»later := x\nlast(«»later) }'
	BodyModel.bindings(source)!
}

fn test_closure_captures_cannot_cross_an_uncaptured_function_boundary() {
	source := 'fn f(«=»x int) {\n' +
		'outer := fn () { inner := fn [«?»x] () { missing(«?»x) } }\n' +
		'after(«»x) }'
	BodyModel.bindings(source)!
}

fn test_capture_of_an_implicit_error_never_targets_an_outer_err() {
	source := 'fn f(«=»err int) { fetch() or {\n' +
		'closure := fn [«?»err] () { captured(«?»err) }\n' +
		'0 }\n' +
		'after(«»err) }'
	BodyModel.bindings(source)!
}

fn test_lambda_parameters_shadow_and_free_names_capture_lexically() {
	source := 'fn f(xs []int, «=»x int, «=»outer int) {\n' +
		'xs.map(|«=x2»x| inner(«x2»x) + captured(«»outer))\n' +
		'xs.filter((|«=»y| parent(«»x) + nested(«»y)))\n' +
		'xs.map(fn [outer] («=»p int) int { explicit(«»p)\n' +
		'return outer })\nafter(«»x)\nmissing(«?»y) }'
	BodyModel.bindings(source)!
}

fn test_lambda_does_not_reopen_an_outer_anonymous_function_boundary() {
	source := 'fn f(xs []int, x int) {\n' +
		'callback := fn [xs] () { xs.map(|«=»v| local(«»v) + ' +
		'hidden(«?»x)) } }'
	BodyModel.bindings(source)!
}

fn test_deep_capture_navigation_does_not_use_the_call_stack() {
	depth := 10000
	content := 'fn f(x int) {' + 'call(fn [x] () {'.repeat(depth) +
		'last(x)' + '})'.repeat(depth) + '}'
	bindings := BodyModel.bindings(content)!
	offset := content.index('last(x)')? + 5
	link := (bindings.definition_at(offset)?).link
	assert link.target.selection.start == content.index('x int')?
}

fn test_lambda_parameters_and_implicit_error_share_their_body_scope() {
	source := 'fn f(err int) {\n' +
		'apply(|p| { p := 0\nduplicate(«?»p) })\n' +
		'if x := fetch() {} else { err := 0\n' +
		'error_duplicate(«?»err) }\n' +
		'fetch() or { err := 0\nhandler_duplicate(«?»err)\n0 } }'
	BodyModel.bindings(source)!
}

fn test_deep_lambdas_capture_outer_variables_without_recursive_lookup() {
	content := 'fn f(seed int) { callback := ' +
		'|value| '.repeat(10000) + 'seed }'
	bindings := BodyModel.bindings(content)!
	link := (bindings.definition_at(content.last_index('seed')?)?).link
	assert link.target.selection.start == content.index('seed int')?
}

fn test_receiver_and_escaped_capture_names_keep_original_targets() {
	source := 'fn («=»self Item) f(«=»@type int) {\n' +
		'cb := fn [mut self, «»@type] () { use(«»self)\n' +
		'next(«»@type) } }'
	BodyModel.bindings(source)!
}

fn test_escaped_discard_names_do_not_create_local_targets() {
	source := 'fn f() { «?»@_ := 1\nuse(«?»@_) }'
	BodyModel.bindings(source)!
}

fn test_sibling_scope_index_keeps_guards_and_implicit_bindings_separate() {
	source := 'fn f(«=»err int) { if «=err2»err := fetch() { ' +
		'success(«err2»err) }\n' +
		'else { failure(«?»err) }\n' +
		'if value := fetch() { «=err3»err := value\n' +
		'inner(«err3»err) }\n' +
		'else { other(«?»err) }\n' +
		'after(«»err) }'
	BodyModel.bindings(source)!
}

fn test_many_sibling_captures_query_in_both_source_directions() {
	content := 'fn f(value int) {' +
		'{ copy := value\ncall(fn [value] () { use(value) }) }'.repeat(5000) +
		'after(value) }'
	lexical := BodyModel.bindings(content)!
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
	before := BodyModel.bindings(content)!
	point := content.last_index('value')?
	expected := before.definition_at(point)?
	updated := content.replace('use(value)', 'use(missing)')
	changed := BodyModel.bindings(updated)!
	assert voidptr(changed) != voidptr(before)
	assert changed.definition_at(point) == none
	assert before.definition_at(point)? == expected
}

fn test_rename_simulation_preserves_cached_names_and_capture_targets() {
	content := 'fn f(seed int, occupied int) {
' +
		'inner := fn [seed] () { use(seed) }
use(seed) }'
	lexical := BodyModel.bindings(content)!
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
