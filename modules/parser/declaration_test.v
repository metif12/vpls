module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntaxshape { Shape }

fn test_multi_binding_and_mutable_guards_preserve_binding_order() {
	sources := [
		'if a, b := fetch() { consume(a, b) }',
		'if mut a, mut b := fetch() { consume(a, b) } else {}',
		'if mut value := fetch() { consume(value) }',
		'if a,\n b :=\n fetch() {}',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		shape := Shape.new(parsed.tree, [.guard_expression])
		assert shape.kinds.filter(it == .guard_expression).len == 1
	}
	source := 'if mut a, b := fetch() {}'
	parsed := Parse.expression(Lexed.new(source))!
	shape := Shape.new(parsed.tree, [.guard_bindings, .guard_binding])
	assert shape.texts[.guard_bindings] == ['mut a, b']
	assert shape.texts[.guard_binding] == ['mut a']
	for invalid in ['if a, b {}', 'if mut a {}', 'if a, := fetch() {}'] {
		assert Parse.expression(Lexed.new(invalid))!.diagnostics.len > 0
	}
}

fn test_local_modifiers_and_goto_preserve_source_form() {
	statements := [
		'static value := 1',
		'static mut value := 1',
		'mut static value := 1',
		'shared state := create()',
		'atomic count := 0',
		'mut volatile value := load()',
		'volatile value := load()',
		'shared := 1',
	]
	for statement in statements {
		source := 'fn work() { ${statement} }'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, statement
		shape := Shape.new(parsed.tree, [.local_declaration])
		assert shape.texts[.local_declaration] == [statement]
	}
	source := 'fn work() { goto done\n done: return }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.label_reference])
	assert shape.texts[.label_reference] == ['done']
	assert shape.kinds.contains(.goto_statement)
	broken := 'fn work() { goto\n next() }'
	assert Parse.file(Lexed.new(broken))!.diagnostics.len == 1
}

fn test_operator_method_names_preserve_tokens() {
	operators := [
		'+',
		'-',
		'*',
		'/',
		'%',
		'**',
		'==',
		'!=',
		'<',
		'<=',
		'>',
		'>=',
		'|',
		'^',
		'[]',
		'[]=',
	]
	for operator in operators {
		signature := 'fn (value Item) ${operator} (other Item) Item'
		source := signature + ' { return value }'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, operator
		shape := Shape.new(parsed.tree, [.operator_name])
		assert shape.texts[.operator_name] == [operator]
		assert shape.kinds.contains(.receiver)
	}
	for source in ['fn +(value int) {}', 'fn (a Item) +=(b Item) {}'] {
		assert Parse.file(Lexed.new(source))!.diagnostics.len > 0
	}
}

fn test_aggregate_extensions_share_type_and_signature_parsing() {
	source := 'struct Item[T] implements Reader[T], pkg.Writer {\n' +
		'pub module_mut:\n volatile state int @[custom]\n}\n' +
		'interface Reader { read[T](value T) !T @[custom] }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	text_kinds := [Kind.implements_clause, .member_section, .interface_method]
	shape := Shape.new(parsed.tree, text_kinds)
	clause := 'implements Reader[T], pkg.Writer'
	assert shape.texts[.implements_clause] == [clause]
	assert shape.texts[.member_section] == ['pub module_mut:']
	assert shape.texts[.interface_method] == ['read[T](value T) !T @[custom]']
	assert shape.kinds.filter(it == .generic_parameters).len == 2
	union_source := 'union Value implements Reader { volatile data int }'
	assert Parse.file(Lexed.new(union_source))!.diagnostics.len == 0
}

fn test_volatile_name_and_modifier_have_distinct_field_names() {
	source := 'struct Item { volatile int\n volatile state int\n' +
		' volatile int = 1\n volatile int @[custom]\n}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.declaration_name])
	expected := ['Item', 'volatile', 'state', 'volatile', 'volatile']
	assert shape.texts[.declaration_name] == expected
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
