module parser

import modules.lexer { Lexed }
import modules.syntax { Kind }
import modules.testkit.syntax as syntaxkit { Shape }

fn test_builtin_type_and_value_forms() {
	sources := [
		'sizeof(int)',
		'sizeof([]?&Item)',
		'sizeof(map[string][]int)',
		'sizeof(fn (int) !int)',
		'sizeof(shared Item)',
		'sizeof[Box[T]]()',
		'isreftype(&item)',
		'isreftype[map[string]int]()',
		'typeof(value.field).name',
		'typeof[fn () int]().name',
		'__offsetof(pkg.Item[T], field)',
		'dump(value + 1)',
		'_likely_(value > 0)',
		'_unlikely_(ready())',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
	source := 'sizeof[[]int]()'
	parsed := Parse.expression(Lexed.new(source))!
	expected := [
		Kind.builtin_expression,
		.type_argument,
		.array_type,
		.named_type,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
}

fn test_builtin_recovery_preserves_following_function() {
	prefixes := ['dump(', 'sizeof[', 'sizeof([]', '__offsetof(Item,']
	for prefix in prefixes {
		source := 'fn broken() { ' + prefix + '\nfn next() {}'
		parsed := Parse.file(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, prefix
		mut children := parsed.tree.root().children()
		assert children.next()?.kind == .function_declaration
		assert children.next()?.text() == 'fn next() {}', prefix
	}
	for source in ['dump()', 'sizeof[]()', '__offsetof(Item)', 'dump(1, 2)'] {
		assert Parse.expression(Lexed.new(source))!.diagnostics.len > 0
	}
}

fn test_deep_builtin_calls_use_task_storage() {
	depth := 10000
	prefix := 'dump('.repeat(depth) + 'value'
	closed := prefix + ')'.repeat(depth)
	assert Parse.expression(Lexed.new(closed))!.diagnostics.len == 0
	assert Parse.expression(Lexed.new(prefix))!.diagnostics.len == depth
}
