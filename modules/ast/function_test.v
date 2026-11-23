module ast

import modules.lexer { Lexed }
import modules.parser { EntryPoint }

fn test_function_signature_keeps_receiver_and_grouped_names() {
	source := 'fn (mut r Box[T]) convert[T](x, y int, rest ...T) ![]T {' +
		' local := fn (hidden bool) {}\nreturn []T{} }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	mut functions := Children.new[Function](parsed.tree.root())
	function := functions.next()?
	assert functions.next() == none
	receiver := function.receiver()?
	mut receiver_names := Children.new[Name](receiver.syntax)
	assert receiver_names.next()?.text() == 'r'
	assert receiver.typ()?.syntax.text().trim_space() == 'Box[T]'
	mut parameters := function.parameters()
	group := parameters.next()?
	mut names := Children.new[Name](group.syntax)
	assert names.next()?.text() == 'x'
	assert names.next()?.text() == 'y'
	assert names.next() == none
	assert group.typ()?.syntax.text().trim_space() == 'int'
	rest := parameters.next()?
	assert rest.typ()?.syntax.kind == .variadic_type
	assert parameters.next() == none
	assert function.syntax.lookup(.generic_parameters)?.text() == '[T]'
}

fn test_foreign_interface_anonymous_and_function_type_signatures() {
	sources := {
		'fn C.run(&char, count int) int':  EntryPoint.file
		'fn (int, value string) !':        .type_expression
		'fn (x int) bool { return true }': .expression
	}
	for source, entry in sources {
		parsed := entry.parse(Lexed.new(source))!
		assert parsed.diagnostics.len == 0
		mut functions := Children.new[Function](parsed.tree.root())
		function := functions.next()?
		assert function.receiver() == none
		mut parameters := function.parameters()
		first := parameters.next()?
		assert first.typ() != none
		mut names := Children.new[Name](first.syntax)
		assert (names.next() != none) == (entry == .expression)
		assert names.next() == none
		assert (parameters.next() != none) == (entry != .expression)
		assert parameters.next() == none
	}
	parsed := EntryPoint.file.source('interface Reader { read(x int) bool }')!
	mut walk := parsed.tree.walk()
	mut count := 0
	for node in walk {
		function := Function.cast(node) or { continue }
		assert node.kind == .interface_method
		mut parameters := function.parameters()
		parameter := parameters.next()?
		assert parameter.typ()?.syntax.text().trim_space() == 'int'
		mut names := Children.new[Name](parameter.syntax)
		assert names.next()?.text() == 'x'
		assert parameters.next() == none
		count++
	}
	assert count == 1
}

fn test_recovery_views_do_not_invent_missing_signature_parts() {
	sources := ['fn f(', 'fn f(x, y', 'fn f() {', 'fn f()', '@[inline]\nfn f()']
	for source in sources {
		parsed := EntryPoint.file.source(source)!
		mut functions := Children.new[Function](parsed.tree.root())
		function := functions.next()?
		assert function.receiver() == none
		mut parameters := function.parameters()
		if source == 'fn f(x, y' {
			parameter := parameters.next()?
			assert parameter.typ() == none
			mut names := Children.new[Name](parameter.syntax)
			assert names.next()?.text() == 'x'
			assert names.next()?.text() == 'y'
		}
		assert parameters.next() == none
		assert Function.cast(parsed.tree.root()) == none
		assert Parameter.cast(function.syntax) == none
	}
}

fn test_static_method_view_refines_owner_and_terminal_name() {
	forms := {
		'fn Store.make() {}':            true
		'fn Store. /*中*/ @map[T]() {}': true
		'fn make() {}':                  false
		'fn (s Store) make() {}':        false
		'fn C.make()':                   false
		'fn api.Store.make() {}':        false
	}
	for content, expected in forms {
		parsed := EntryPoint.file.source(content)!
		mut nodes := parsed.tree.root().children()
		method := StaticMethod.cast(nodes.node()?) or {
			assert !expected, content
			continue
		}
		assert expected, content
		assert method.owner.text() == 'Store'
		assert method.owner.end < method.name.start
	}
}
