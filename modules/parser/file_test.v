module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }

fn test_file_declarations_and_function_body() {
	source := 'module sample\n' +
		'import os\n' +
		'pub const limit = 2 + 3\n' +
		'type Count = int\n' +
		'type Value = int | string\n' +
		'pub fn add(a, b int) int {\n' +
		' mut sum := a + b\n' +
		' sum += 1\n' +
		' return sum\n' +
		'}\n'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, '${parsed.diagnostics}'
	assert parsed.tree.root().text() == source
	mut kinds := []Kind{}
	mut items := parsed.tree.root().children()
	for item in items {
		if item.kind != .token {
			kinds << item.kind
		}
	}
	expected := [
		Kind.module_declaration,
		.import_declaration,
		.const_declaration,
		.type_declaration,
		.type_declaration,
		.function_declaration,
	]
	assert kinds == expected
}

fn test_methods_generics_and_foreign_signatures() {
	sources := [
		'fn identity[T](x T) T { return x }',
		'fn (mut s State) reset() { s.value = 0 }',
		'fn (State) ready() bool { return true }',
		'fn (shared s State) inspect() int { return s.value }',
		'fn C.read(fd int, buffer &u8, n usize) int',
		'fn JS.log(string)',
		'type Callback[T] = fn(T) !T',
	]
	for source in sources {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_import_forms() {
	sources := [
		'import os as system',
		'import modules.rpc { Codec, Request, }',
		'import builtin { type, sizeof }',
		'import os { A\n B }',
		'import os {}',
	]
	for source in sources {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
	}
}

fn test_file_statement_shapes() {
	source := 'fn demo() {\n' +
		' mut a, b := 1, 2\n' +
		' a, b = b, a\n' +
		' a <<= 1\n' +
		' output(a)\n' +
		' { b++ }\n' +
		' return a, b\n' +
		'}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut actual := []Kind{}
	mut walk := parsed.tree.walk()
	for element in walk {
		match element.kind {
			.local_declaration, .assignment_statement, .expression_statement,
			.return_statement {
				actual << element.kind
			}
			else {}
		}
	}
	expected := [
		Kind.local_declaration,
		.assignment_statement,
		.assignment_statement,
		.expression_statement,
		.expression_statement,
		.return_statement,
	]
	assert actual == expected
}

fn test_statement_line_boundaries_and_nested_continuations() {
	sources := [
		'fn f() { x :=\n 1 +\n 2\n return x }',
		'fn f() { x := (1\n + 2)\n return x }',
		'fn f() { x := g(1,\n 2)\n return x }',
		'fn f() { g()\n (h()) }',
		'fn f() { return\n g() }',
		'fn f() { g(); h(); return }',
		'fn f() { x := y is fn()\n g() }',
		'fn f() !\n{ return }\nfn g() {}',
		'type Job = thread\nfn next() {}',
		'fn f() { g()\r h()\r\n return }',
	]
	for source in sources {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
	}
	invalid := [
		'fn f() { a\n = 1 }',
		'fn f() { a\n + b }',
		'fn f() { g() h() }',
		'fn f() { return a\n , b }',
	]
	for source in invalid {
		assert Parse.file(Lexed.new(source))!.diagnostics.len > 0, source
	}
}

fn test_newlines_do_not_turn_next_line_call_into_postfix_call() {
	source := 'fn f() { g()\n (h()) }'
	parsed := Parse.file(Lexed.new(source))!
	mut statements := []string{}
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind == .expression_statement {
			statements << element.text().trim_space()
		}
	}
	assert statements == ['g()', '(h())']
}

fn test_unfinished_declarations_preserve_next_function() {
	prefixes := [
		'fn broken()',
		'fn broken(x int',
		'fn broken[T',
		'fn broken(x Box[int',
		'fn broken() { return g(',
		'fn broken() { x :=',
		'const broken =',
		'type Broken =',
		'import',
		'import os { A',
		'unknown syntax',
	]
	for prefix in prefixes {
		source := prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		mut found := false
		mut walk := parsed.tree.walk()
		for element in walk {
			if element.kind == .function_declaration {
				found = found || element.text() == 'fn next() {}'
			}
		}
		assert found, prefix
		assert parsed.tree.root().text() == source
	}
}

fn test_truncated_files_and_unexpected_closers_make_progress() {
	sources := [
		'',
		'pub',
		'import',
		'import os {',
		'const',
		'type',
		'fn',
		'fn(',
		'fn f() { ) ] , : .. }',
	]
	for source in sources {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.tree.root().text() == source
		if source.len > 0 {
			assert parsed.diagnostics.len > 0, source
		}
	}
}

fn test_sum_type_variants_can_continue_on_next_line() {
	source := 'type Value = int\n | string\n | []u8\nfn next() {}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut found := false
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind == .sum_type {
			assert element.text().trim_space() == 'int\n | string\n | []u8'
			found = true
		}
	}
	assert found
}

fn test_deep_blocks_and_missing_closers_use_task_storage() {
	depth := 10000
	prefix := 'fn f() ' + '{'.repeat(depth) + 'g()'
	closed := Parse.file(Lexed.new(prefix + '}'.repeat(depth)))!
	assert closed.diagnostics.len == 0
	incomplete := Parse.file(Lexed.new(prefix + '\nfn next() {}'))!
	assert incomplete.diagnostics.len == depth
	mut items := incomplete.tree.root().children()
	assert items.next()?.kind == .function_declaration
	assert items.next()?.text() == 'fn next() {}'
}

fn test_receiver_has_one_binding() {
	for source in ['fn () f() {}', 'fn (a A, b B) f() {}'] {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0
		assert parsed.tree.root().text() == source
	}
}
