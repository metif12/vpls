module resolve

import modules.testkit.semantic { BindingModel }

fn test_select_bindings_belong_only_to_their_branch_body() {
	header := 'fn f(«=»input chan int, «=»value int, «=»wait int) {'
	source := header + ' select {\n' +
		'«=input2»input := <-«»input { received(«input2»input) }\n' +
		'«»value = <-input { assigned(«»value) }\n' +
		'input <- «»value { sent(value) }\n' +
		'«»wait { timed(«»input) }\n' +
		'else { idle(«»input) } }\n' +
		'after(input) }'
	bindings := BindingModel.read(source, none)!
	content := bindings.content
	outer := content.index('input chan')?
	last := bindings.definition_at(content.last_index('input)')?)?
	assert last.target.selection.start == outer
	locals := bindings.semantics.bodies[0].locals
	assert locals.filter(it.kind == .receive).len == 1
}

fn test_select_body_redeclaration_is_ambiguous_but_nested_shadowing_is_valid() {
	source := 'fn f(ch chan int) { select {\n' +
		'x := <-ch { x := 1\nambiguous(«?»x) }\n' +
		'«=»y := <-ch { { «=y2»y := 2\ninner(«y2»y) }\n' +
		'outer(«»y) }\n' +
		'else { missing(«?»y) } }\n' +
		'after(x) }'
	BindingModel.read(source, none)!
}

fn test_select_closures_keep_header_and_body_environments_separate() {
	source := 'fn f(«=»value int) { select {\n' +
		'«=value2»value := <-channel(fn [value] () { head(«»value) }) {\n' +
		'call(fn [value] () { body(«value2»value) }) }\n' +
		'else { fallback(«»value) } } }'
	BindingModel.read(source, none)!
}

fn test_invalid_select_receives_never_invent_locals_or_leak_bindings() {
	source := 'fn f(«=»value int, input chan int, «=»object int) { select {\n' +
		'value := 1 { plain(«»value) }\n' +
		'object.field := <-input { member(«»object) }\n' +
		'_ := <-input { discard(«?»_) }\n' +
		'@_ := <-input { escaped(«?»@_) }\n' +
		'else { idle(value) } } }'
	bindings := BindingModel.read(source, none)!
	locals := bindings.semantics.bodies[0].locals
	assert locals.filter(it.kind == .receive).len == 0
}

fn test_lock_headers_and_blocks_preserve_normal_shadowing() {
	source := 'fn f(«=»first int, «=»second int) {\n' +
		'lock «»first; rlock «»second { «=first2»first := initial(«»first)\n' +
		'inside(«first2»first)\nuse(«»second) }\n' +
		'after(«»first) }'
	BindingModel.read(source, none)!
}

fn test_lock_closures_and_select_nesting_share_existing_capture_rules() {
	source := 'fn f(«=»state int, ch chan int) { lock state { select {\n' +
		'«=»item := <-ch { rlock «»state {\n' +
		'call(fn [item] () { captured(«»item) })\n' +
		'call(fn () { absent(«?»item) }) } }\n' +
		'else { missing(«?»item) } } } }'
	BindingModel.read(source, none)!
}

fn test_assembly_host_inputs_and_outputs_do_not_bind_metadata() {
	source := 'fn f(«=»result int, «=»input int, «=»index int, «=»values ' +
		'[]int) {\n' +
		'asm volatile amd64 {\n' +
		'«?»input:\n mov «?»result, «?»input\n' +
		'; "=r" («»result) as «?»input\n' +
		'; [«?»input] "r" («»values[«»index]) as «?»result\n' +
		'"r" («»input)\n; «?»input\n; «?»result\n}\n' +
		'after(«»input) }'
	bindings := BindingModel.read(source, none)!
	assert bindings.semantics.bodies[0].locals.len == 4
}

fn test_assembly_operand_expressions_keep_types_and_closure_scopes() {
	source := 'struct «=»Item {}\n' +
		'fn f[«=»T](«=»value int) {\n' +
		'asm amd64 { ; =r («»value)\n' +
		'; r (call(fn [value] («=»p «»T) { use(«»value, «»p) }))\n' +
		'r («»Item{})\n; memory\n}\n' +
		'missing(«?»p)\n}'
	BindingModel.read(source, none)!
}

fn test_raw_assembly_templates_never_resolve_embedded_spelling_as_v_names() {
	source := 'fn f(«=»value int) {\n' +
		'asm amd64 raw intel { "mov «?»value, \${«?»value}"\n' +
		'; ; "r" («»value)\n; memory\n} }'
	BindingModel.read(source, none)!
}

fn test_concurrency_and_assembly_operand_nesting_use_explicit_storage() {
	depth := 10000
	content := 'fn f(ch chan int, state int) {' +
		'lock state { select { value := <-ch {'.repeat(depth) +
		'asm amd64 { ; =r (value)\n; r (state)\n}' +
		'} } }'.repeat(depth) + '}'
	bindings := BindingModel.read(content, none)!
	point := content.index('value)')?
	link := bindings.definition_at(point)?
	assert link.target.selection.start == content.last_index('value :=')?
	state := bindings.definition_at(content.index('state)')?)?
	assert state.target.selection.start == content.index('state int')?
}
