module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_launch_send_and_receive_binding() {
	sources := [
		'spawn work(1)',
		'go fn (value int) { consume(value) }(1)',
		'channel <- left + right * 2',
		'<-channel or { fallback }',
		'spawn work() == other',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
	}
	source := 'channel <- left + right'
	parsed := Parse.expression(Lexed.new(source))!
	expected := [
		Kind.send_expression,
		.name,
		.binary_expression,
		.name,
		.name,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
	received := Parse.expression(Lexed.new('<-channel or { 0 }'))!
	shape := Shape.new(received.tree, [.prefix_expression])
	assert shape.kinds[0] == .or_expression
	assert shape.texts[.prefix_expression] == ['<-channel']
	launched := Parse.expression(Lexed.new('spawn work() + other'))!
	launch := Shape.new(launched.tree, [.launch_expression])
	assert launch.kinds[0] == .launch_expression
	assert launch.texts[.launch_expression] == ['spawn work() + other']
}

fn test_lock_clauses_preserve_access_modes_and_objects() {
	source := 'lock first, second; rlock state.value { return state.value }'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.lock_clause])
	expected := ['lock first, second', 'rlock state.value']
	assert shape.texts[.lock_clause] == expected
	assert shape.kinds[0] == .lock_expression
	assert shape.kinds.filter(it == .block).len == 1
	for text in ['rlock value { value }', 'lock object.field[0] { work() }'] {
		assert Parse.expression(Lexed.new(text))!.diagnostics.len == 0
	}
	assert Parse.expression(Lexed.new('lock {}'))!.diagnostics.len == 0
}

fn test_select_branches_keep_receive_assignment_send_timeout_and_else() {
	source := 'select {\n' +
		' value := <-input { consume(value) }\n' +
		' value = <-input { consume(value) }\n' +
		' output <- value { sent() }\n' +
		' <-signal { ready() }\n' +
		' timeout * 2 { expired() }\n' +
		' else { idle() }\n}'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.local_declaration, .assignment_statement])
	assert shape.kinds[0] == .select_expression
	assert shape.kinds.filter(it == .select_branch).len == 6
	assert shape.kinds.filter(it == .send_expression).len == 1
	assert shape.texts[.local_declaration] == ['value := <-input']
	assert shape.texts[.assignment_statement] == ['value = <-input']
	assert Parse.expression(Lexed.new('select {}'))!.diagnostics.len == 0
}

fn test_concurrency_recovery_keeps_later_file_declarations() {
	prefixes := [
		'spawn',
		'channel <-',
		'lock value',
		'lock value {',
		'select {',
		'select { value := <-input { consume(',
	]
	for prefix in prefixes {
		source := 'fn broken() { ' + prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		mut children := parsed.tree.root().children()
		assert children.next()?.kind == .function_declaration
		assert children.next()?.text() == 'fn next() {}', prefix
	}
	for source in ['select { , }', 'select { x := }', 'lock x, {}'] {
		assert Parse.expression(Lexed.new(source))!.diagnostics.len > 0
	}
}

fn test_concurrency_nesting_uses_task_storage() {
	depth := 10000
	locked := 'lock value { '.repeat(depth) + '0' + '}'.repeat(depth)
	assert Parse.expression(Lexed.new(locked))!.diagnostics.len == 0
	prefix := 'select { else { '.repeat(depth) + '0'
	closed := prefix + '}}'.repeat(depth)
	assert Parse.expression(Lexed.new(closed))!.diagnostics.len == 0
	assert Parse.expression(Lexed.new(prefix))!.diagnostics.len == depth * 2
}
