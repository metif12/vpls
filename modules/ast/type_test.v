module ast

import modules.parser { EntryPoint }

fn test_type_children_preserve_syntactic_operands_without_expressions() {
	cases := {
		'map[string][]int':        ['string', '[]int']
		'Box[int, string]':        ['Box', 'int', 'string']
		'[size + 1]&Item':         ['&Item']
		'(int, ?string)':          ['int', '?string']
		'fn (x int) bool':         ['bool']
		'typeof(call())':          []string{}
		'struct { field string }': []string{}
		'union { value int }':     []string{}
	}
	for source, expected in cases {
		parsed := EntryPoint.type_expression.source(source)!
		assert parsed.diagnostics.len == 0
		mut roots := Children.new[TypeRef](parsed.tree.root())
		typ := roots.next()?
		mut children := Children.new[TypeRef](typ.syntax)
		mut texts := []string{}
		for child in children {
			texts << child.syntax.text().trim_space()
		}
		assert texts == expected
		assert roots.next() == none
		assert TypeRef.cast(parsed.tree.root()) == none
	}
}

fn test_deep_type_views_are_iterative_and_keep_the_original_tree() {
	depth := 10000
	parsed := EntryPoint.type_expression.source('[]'.repeat(depth) + 'int')!
	assert parsed.diagnostics.len == 0
	mut roots := Children.new[TypeRef](parsed.tree.root())
	mut current := roots.next()?
	for _ in 0 .. depth {
		assert current.syntax.kind == .array_type
		assert voidptr(current.syntax.tree) == voidptr(parsed.tree)
		mut children := Children.new[TypeRef](current.syntax)
		current = children.next()?
		assert children.next() == none
	}
	assert current.syntax.text() == 'int'
}
