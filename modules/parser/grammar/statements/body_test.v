module parser

import modules.testkit.syntax { Shape }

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
		'mut shared := false',
		'mut atomic count := 0',
	]
	for statement in statements {
		source := 'fn work() { ${statement} }'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len == 0, statement
		shape := Shape.new(parsed.tree, [.local_declaration])
		assert shape.texts[.local_declaration] == [statement]
	}
	source := 'fn work() { goto done\n done: return }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.label_reference])
	assert shape.texts[.label_reference] == ['done']
	assert shape.kinds.contains(.goto_statement)
	broken := 'fn work() { goto\n next() }'
	assert EntryPoint.file.source(broken)!.diagnostics.len == 1
}
