module parser

import modules.lexer { Lexed }
import modules.testkit.syntaxshape { Shape }

fn test_comptime_retains_all_branches_and_declaration_contexts() {
	source := '$if linux {\nfn platform() {}\n} $else $if windows {\n' +
		'fn platform() {}\n} $else {\nfn platform() {}\n}\n' +
		'struct Item {\n$if debug {\nvalue int\n} $else {\nother int\n}\n}\n' +
		'fn inspect[T](value T) {\n$for field in T.fields {\n' +
		'$if field.typ is string { print(value.$(field.name)) }\n}\n}'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, parsed.diagnostics.str()
	shape := Shape.new(parsed.tree, [.field_declaration])
	assert shape.kinds.filter(it == .comptime_if).len == 4
	assert shape.kinds.filter(it == .comptime_for).len == 1
	assert shape.kinds.filter(it == .comptime_member).len == 1
	assert shape.texts[.field_declaration] == ['value int', 'other int']
}

fn test_comptime_intrinsics_types_and_reflection_calls() {
	sources := [
		'$embed_file("asset.txt").to_string()',
		'$env("HOME")',
		'$d("size", 8)',
		'$if T is $struct { true } $else { false }',
		'$if T is []int { true } $else { false }',
		'$match T { int { 1 } string { 2 } else { 0 } }',
		'value.$method()',
		'value.$(method.name)(argument)',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, '${source}: ${parsed.diagnostics}'
	}
}

fn test_nested_comptime_uses_task_storage_and_recovers() {
	depth := 10000
	prefix := '$if flag { '.repeat(depth)
	closed := prefix + 'fn leaf() {}' + ' }'.repeat(depth)
	assert Parse.file(Lexed.new(closed))!.diagnostics.len == 0
	assert Parse.file(Lexed.new(prefix))!.diagnostics.len == depth
}

fn test_damaged_nested_declarations_terminate_and_preserve_source() {
	sources := [
		'$if flag { fn broken }',
		'fn () { union\x80{} }',
		'fn () { struct\x80{} }',
		'fn () { enum\x80{} }',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, source
		assert parsed.tree.root().text() == source
	}
}
