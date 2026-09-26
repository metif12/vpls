module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }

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
	expected := [
		Kind.local_declaration,
		.assignment_statement,
		.assignment_statement,
		.expression_statement,
		.expression_statement,
		.return_statement,
	]
	shape := Shape.new(parsed.tree, [])
	actual := shape.kinds.filter(it in expected)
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
		'fn f() { a\n + b }',
	]
	for source in sources {
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
	}
	invalid := [
		'fn f() { a\n = 1 }',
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
		shape := Shape.new(parsed.tree, [.function_declaration])
		assert 'fn next() {}' in shape.texts[.function_declaration], prefix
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

fn test_public_declarations_keep_supported_kinds() {
	declarations := [
		'fn work() {}',
		'const value = 1',
		'type Count = int',
		'__global value int',
		'struct Item {}',
		'union Value {}',
		'enum Status { ready }',
		'interface Reader { read() int }',
	]
	for declaration in declarations {
		source := 'pub ' + declaration
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, declaration
		assert parsed.tree.root().text() == source
	}
}

fn test_invalid_public_declarations_report_once_and_preserve_next_item() {
	declarations := {
		'module sample': Kind.module_declaration
		'import os':     Kind.import_declaration
		'unknown':       Kind.error
		'123':           Kind.error
		'???':           Kind.error
	}
	for declaration, kind in declarations {
		source := 'pub ${declaration}\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 1, source
		diagnostic := parsed.diagnostics[0]
		assert diagnostic.code == .expected_declaration
		assert diagnostic.start == 4
		mut items := parsed.tree.root().children()
		assert items.next()?.kind == kind
		assert items.next()?.text() == 'fn next() {}'
	}
	truncated := Parse.file(Lexed.new('pub'))!
	assert truncated.diagnostics.len == 1
	assert truncated.diagnostics[0].code == .expected_declaration
}

fn test_bare_directives_are_independent_file_items() {
	source := '#include <first.h>\n#define LIMIT 1\nfn next() {}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut items := parsed.tree.root().children()
	first := items.next()?
	second := items.next()?
	assert first.kind == .directive
	assert first.text() == '#include <first.h>\n'
	assert second.kind == .directive
	assert second.text() == '#define LIMIT 1\n'
	assert items.next()?.text() == 'fn next() {}'
}

fn test_prefixed_directives_recover_without_consuming_next_directive() {
	prefixes := ['pub ', '@[inline]\npub ']
	for prefix in prefixes {
		source := prefix + '#include <first.h>\n' +
			'#define LIMIT 1\nfn next() {}'
		input := Lexed.new(source)
		parsed := Parse.file(input)!
		assert parsed.diagnostics.len == 1, prefix
		assert parsed.diagnostics[0].code == .expected_declaration
		assert parsed.diagnostics[0].start == prefix.len
		mut items := parsed.tree.root().children()
		invalid := items.next()?
		assert invalid.kind == .error
		assert invalid.text() == prefix + '#include <first.h>\n'
		assert items.next()?.text() == '#define LIMIT 1\n'
		assert items.next()?.text() == 'fn next() {}'
		model := SyntaxModel{ input: input, entry: .file }
		model.verify(parsed)
	}
}

fn test_declaration_recovery_stops_before_bare_directives() {
	source := 'unknown syntax\n#include <first.h>\nfn next() {}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	mut items := parsed.tree.root().children()
	assert items.next()?.text() == 'unknown syntax\n'
	assert items.next()?.kind == .directive
	assert items.next()?.text() == 'fn next() {}'
}

fn test_declaration_extension_recovery_preserves_later_function() {
	prefixes := [
		'struct Item implements',
		'struct Item implements Reader,',
		'interface Item { read[T',
		'fn (a Item) + (',
		'fn work() { if a, b :=',
		'fn work() { static mut',
	]
	for prefix in prefixes {
		source := prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		mut children := parsed.tree.root().children()
		children.next()?
		assert children.next()?.text() == 'fn next() {}', prefix
	}
}

fn test_scripts_forward_signatures_and_local_types() {
	source := 'const C.LIMIT int\nfn declared(value int) int\n' +
		'@[use_once]\n#include <header.h>\n' +
		'mut values := []int{}\nvalues << 1\n' +
		'fn main() { struct Local { a int b int }\n' +
		'assert 2 in 1 .. 4\nmut ok := false\nok ||= true\n' +
		'type := 33\nassert type == 33 }'
	assert Parse.file(Lexed.new(source))!.diagnostics.len == 0
	broken := '__global (value = fn () {\nstruct Local {}'
	parsed := Parse.file(Lexed.new(broken))!
	assert parsed.diagnostics.len > 0
	shape := Shape.new(parsed.tree, [.struct_declaration])
	assert shape.texts[.struct_declaration] == ['struct Local {}']
}
