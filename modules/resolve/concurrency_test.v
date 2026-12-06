module resolve

import modules.testkit.semantic { BindingModel }

fn test_select_bindings_belong_only_to_their_branch_body() {
	content := 'fn f(input chan int, value int, wait int) { select {\n' +
		'input := <-input { received(input) }\n' +
		'value = <-input { assigned(value) }\n' +
		'input <- value { sent(value) }\n' +
		'wait { timed(input) }\nelse { idle(input) } }\nafter(input) }'
	bindings := BindingModel.read(content, none)!
	outer := content.index('input chan')?
	expected := {
		'input { received': outer
		'input) }\nvalue':  content.index('input :=')?
		'value =':          content.index('value int')?
		'value) }\ninput':  content.index('value int')?
		'value { sent':     content.index('value int')?
		'wait {':           content.index('wait int')?
		'input) }\nelse':   outer
		'input) } }':       outer
		'input) }':         content.index('input :=')?
	}
	bindings.expect(expected)
	last := bindings.definition_at(content.last_index('input)')?)?
	assert last.target.selection.start == outer
	locals := bindings.semantics.bodies[0].locals
	assert locals.filter(it.kind == .receive).len == 1
}

fn test_select_body_redeclaration_is_ambiguous_but_nested_shadowing_is_valid() {
	content := 'fn f(ch chan int) { select {\n' +
		'x := <-ch { x := 1\nambiguous(x) }\n' +
		'y := <-ch { { y := 2\ninner(y) }\nouter(y) }\n' +
		'else { missing(y) } }\nafter(x) }'
	bindings := BindingModel.read(content, none)!
	expected := {
		'x) }\ny': -1
		'y) }\no': content.index('y := 2')?
		'y) }\ne': content.index('y := <-')?
		'y) } }':  -1
		'x) }':    -1
	}
	bindings.expect(expected)
}

fn test_select_closures_keep_header_and_body_environments_separate() {
	content := 'fn f(value int) { select {\n' +
		'value := <-channel(fn [value] () { head(value) }) {\n' +
		'call(fn [value] () { body(value) }) }\n' +
		'else { fallback(value) } } }'
	bindings := BindingModel.read(content, none)!
	expected := {
		'value) }) {': content.index('value int')?
		'value) }) }': content.index('value :=')?
		'value) } }':  content.index('value int')?
	}
	bindings.expect(expected)
}

fn test_invalid_select_receives_never_invent_locals_or_leak_bindings() {
	content := 'fn f(value int, input chan int, object int) { select {\n' +
		'value := 1 { plain(value) }\n' +
		'object.field := <-input { member(object) }\n' +
		'_ := <-input { discard(_) }\n' +
		'@_ := <-input { escaped(@_) }\n' +
		'else { idle(value) } } }'
	bindings := BindingModel.read(content, none)!
	expected := {
		'value) }\nobject': content.index('value int')?
		'object) }':        content.index('object int')?
		'_) }':             -1
		'@_) }':            -1
	}
	bindings.expect(expected)
	locals := bindings.semantics.bodies[0].locals
	assert locals.filter(it.kind == .receive).len == 0
}

fn test_lock_headers_and_blocks_preserve_normal_shadowing() {
	content := 'fn f(first int, second int) {\n' +
		'lock first; rlock second { first := initial(first)\n' +
		'inside(first)\nuse(second) }\nafter(first) }'
	bindings := BindingModel.read(content, none)!
	outer := content.index('first int')?
	expected := {
		'first;':         outer
		'second {':       content.index('second int')?
		'first)\ninside': outer
		'first)\nuse':    content.index('first :=')?
		'second) }':      content.index('second int')?
		'first) }':       outer
	}
	bindings.expect(expected)
}

fn test_lock_closures_and_select_nesting_share_existing_capture_rules() {
	content := 'fn f(state int, ch chan int) { lock state { select {\n' +
		'item := <-ch { rlock state {\n' +
		'call(fn [item] () { captured(item) })\n' +
		'call(fn () { absent(item) }) } }\n' +
		'else { missing(item) } } } }'
	bindings := BindingModel.read(content, none)!
	expected := {
		'state {\n':  content.index('state int')?
		'item) })\n': content.index('item :=')?
		'item) }) }': -1
		'item) } }':  -1
	}
	bindings.expect(expected)
}

fn test_assembly_host_inputs_and_outputs_do_not_bind_metadata() {
	content := 'fn f(result int, input int, index int, values []int) {\n' +
		'asm volatile amd64 {\n' +
		'input:\n mov result, input\n' +
		'; "=r" (result) as input\n' +
		'; [input] "r" (values[index]) as result\n' +
		'"r" (input)\n; input\n; result\n}\nafter(input) }'
	bindings := BindingModel.read(content, none)!
	expected := {
		'input:\n':      -1
		'result, input': -1
		'input\n;':      -1
		'result) as':    content.index('result int')?
		'input\n; [':    -1
		'input]':        -1
		'values[index]': content.index('values []')?
		'index])':       content.index('index int')?
		'result\n"':     -1
		'input)\n;':     content.index('input int')?
		'input\n; r':    -1
		'result\n}':     -1
		'input) }':      content.index('input int')?
	}
	bindings.expect(expected)
	assert bindings.semantics.bodies[0].locals.len == 4
}

fn test_assembly_operand_expressions_keep_types_and_closure_scopes() {
	content := 'struct Item {}\nfn f[T](value int) {\n' +
		'asm amd64 { ; =r (value)\n' +
		'; r (call(fn [value] (p T) { use(value, p) }))\n' +
		'r (Item{})\n; memory\n}\nmissing(p)\n}'
	bindings := BindingModel.read(content, none)!
	expected := {
		'value)\n;': content.index('value int')?
		'T) {':      content.index('[T]')? + 1
		'value, p)': content.index('value int')?
		'p) }))':    content.index('p T')?
		'Item{})':   content.index('Item {}')?
		'p)\n}':     -1
	}
	bindings.expect(expected)
}

fn test_raw_assembly_templates_never_resolve_embedded_spelling_as_v_names() {
	content := 'fn f(value int) {\n' +
		'asm amd64 raw intel { "mov value, \${value}"\n' +
		'; ; "r" (value)\n; memory\n} }'
	bindings := BindingModel.read(content, none)!
	expected := {
		'value,':    -1
		'value}"':   -1
		'value)\n;': content.index('value int')?
	}
	bindings.expect(expected)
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
