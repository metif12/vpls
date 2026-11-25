module parser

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
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
	source := 'sizeof[[]int]()'
	parsed := EntryPoint.expression.source(source)!
	expected := [
		Kind.builtin_expression,
		.type_argument,
		.array_type,
		.named_type,
	]
	assert Shape.new(parsed.tree, []).kinds == expected
}

fn test_contextual_shared_in_type_or_value_positions() {
	cases := {
		'owners[shared]':           Kind.name
		'owners[shared & mask]':    .binary_expression
		'owners[shared[index](x)]': .call_expression
		'sizeof(shared.field)':     .member_expression
		'sizeof(shared())':         .call_expression
		'sizeof(&[1])':             .array_literal
		'sizeof(&[]int{len: 1})':   .prefix_expression
		'slots[&[1]]':              .index_expression
		'sizeof([1])':              .array_literal
		'read[shared []Item](x)':   .modified_type
		'sizeof(shared Item)':      .modified_type
	}
	for source, kind in cases {
		parsed := EntryPoint.expression.source(source)!
		assert parsed.diagnostics.len == 0, source
		kinds := Shape.new(parsed.tree, []).kinds
		assert kind in kinds, source
		modified := kinds.contains(.modified_type)
		assert modified == (kind == .modified_type), source
	}
}

fn test_builtin_recovery_preserves_following_function() {
	prefixes := ['dump(', 'sizeof[', 'sizeof([]', '__offsetof(Item,']
	for prefix in prefixes {
		source := 'fn broken() { ' + prefix + '\nfn next() {}'
		parsed := EntryPoint.file.source(source)!
		assert parsed.diagnostics.len > 0, prefix
		mut children := parsed.tree.root().children()
		assert children.next()?.kind == .function_declaration
		assert children.next()?.text() == 'fn next() {}', prefix
	}
	for source in ['dump()', 'sizeof[]()', '__offsetof(Item)', 'dump(1, 2)'] {
		assert EntryPoint.expression.source(source)!.diagnostics.len > 0
	}
}

fn test_deep_builtin_calls_use_task_storage() {
	depth := 10000
	prefix := 'dump('.repeat(depth) + 'value'
	closed := prefix + ')'.repeat(depth)
	assert EntryPoint.expression.source(closed)!.diagnostics.len == 0
	assert EntryPoint.expression.source(prefix)!.diagnostics.len == depth
}
