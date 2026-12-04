module syntax

import strings

fn test_walk_skips_complete_subtrees_without_losing_boundary_tokens() {
	mut builder := Builder{}
	builder.reserve(0)
	root := builder.start()
	for _ in 0 .. 1024 {
		node := builder.start()
		builder.token(.identifier, 2)
		builder.token(.whitespace, 1)
		builder.complete(node, .name)
	}
	builder.token(.eof, 0)
	builder.complete(root, .root)
	tree := builder.build('ab '.repeat(1024))!
	mut tail := tree.walk()
	tail.skip_before(3069)
	assert tail.next()?.kind == .name
	assert tail.token()?.text() == 'ab'
	assert tail.next()?.text() == ' '
	assert tail.next()?.token == .eof
	assert tail.next() == none
	mut inside := tree.walk()
	inside.skip_before(3070)
	assert inside.next()?.text() == 'ab'
	inside.skip_before(0)
	assert inside.next()?.text() == ' '
	mut shallow := tree.root().children()
	shallow.skip_before(3070)
	assert shallow.next()?.kind == .name
	assert shallow.next()?.token == .eof
	mut past := tree.walk()
	past.skip_before(3073)
	assert past.next() == none
}

fn test_trailing_trivia_borrows_only_contiguous_final_tokens() {
	mut builder := Builder{}
	root_marker := builder.start()
	name_marker := builder.start()
	builder.token(.identifier, 1)
	builder.token(.whitespace, 1)
	builder.token(.line_comment, 3)
	builder.token(.whitespace, 1)
	builder.complete(name_marker, .name)
	builder.token(.eof, 0)
	builder.complete(root_marker, .root)
	tree := builder.build('x\n//d\n')!
	name := tree.root().lookup(.name)?
	mut tail := name.trivia()
	expected := ['\n', '//d', '\n']
	for value in expected {
		token := tail.next()?
		assert token.text() == value
		assert voidptr(token.tree) == voidptr(tree)
		mut nested := token.trivia()
		assert nested.next() == none
	}
	assert tail.next() == none
	mut root_tail := tree.root().trivia()
	assert root_tail.next() == none
}

fn test_preceding_nodes_build_relative_tree() {
	mut builder := Builder{}
	root_marker := builder.start()
	name_marker := builder.start()
	builder.token(.identifier, 1)
	name_node := builder.complete(name_marker, .name)
	sum_marker := builder.precede(name_node)
	builder.token(.plus, 1)
	name_marker_2 := builder.start()
	builder.token(.identifier, 1)
	builder.complete(name_marker_2, .name)
	builder.complete(sum_marker, .binary_expression)
	builder.token(.eof, 0)
	builder.complete(root_marker, .root)
	tree := builder.build('a+b')!
	assert tree.root().text() == 'a+b'
	mut root_children := tree.root().children()
	binary := root_children.next()?
	assert binary.kind == .binary_expression
	assert binary.start == 0
	assert binary.end == 3
	mut single := Walk.single(binary)
	assert single.node()? == binary
	assert single.node() == none

	mut children := binary.children()
	assert children.next()?.text() == 'a'
	assert children.next()?.text() == '+'
	assert children.next()?.text() == 'b'
	assert children.next() == none
	assert root_children.next()?.token == .eof
	assert root_children.next() == none
	assert tree.root().lookup(.name) == none
	assert binary.lookup(.name)?.text() == 'a'
	mut selected := binary.children()
	assert selected.seek(.name)?.text() == 'a'
	assert selected.next()?.token == .plus
	assert selected.seek(.name)?.text() == 'b'
	assert selected.seek(.name) == none
	assert selected.next() == none
	mut nodes := binary.children()
	assert nodes.node()?.text() == 'a'
	assert nodes.node()?.text() == 'b'
	assert nodes.node() == none
	mut cursor := tree.walk()
	assert cursor.at_offset(0, .binary_expression)? == binary
	assert cursor.at_offset(0, .block) == none
	assert cursor.at_offset(0, .name)?.text() == 'a'
	assert cursor.at_offset(2, .name)?.text() == 'b'
	mut nested := tree.walk()
	expected := [Kind.root, .binary_expression, .name, .name]
	for kind in expected {
		assert nested.node()?.kind == kind
	}
	assert nested.node() == none
	assert builder.build('a+b')!.root().text() == 'a+b'
}

fn test_empty_nodes_have_zero_width_and_no_children() {
	mut builder := Builder{}
	root_marker := builder.start()
	missing_marker := builder.start()
	builder.complete(missing_marker, .missing)
	builder.token(.eof, 0)
	builder.complete(root_marker, .root)
	tree := builder.build('')!
	mut children := tree.root().children()
	missing := children.next()?
	assert missing.start == missing.end
	mut nodes := tree.root().children()
	assert nodes.node()?.kind == .missing
	assert nodes.node() == none
	mut empty := missing.children()
	assert empty.next() == none
	mut leaf_children := children.next()?.children()
	assert leaf_children.next() == none
}

fn test_chained_parents_preserve_input_and_child_order() {
	mut builder := Builder{}
	root_marker := builder.start()
	name_marker := builder.start()
	builder.token(.identifier, 1)
	name_node := builder.complete(name_marker, .name)
	sum_marker := builder.precede(name_node)
	builder.token(.plus, 1)
	name_marker_2 := builder.start()
	builder.token(.identifier, 1)
	builder.complete(name_marker_2, .name)
	sum := builder.complete(sum_marker, .binary_expression)
	outer_marker := builder.precede(sum)
	builder.token(.plus, 1)
	name_marker_3 := builder.start()
	builder.token(.identifier, 1)
	builder.complete(name_marker_3, .name)
	builder.complete(outer_marker, .binary_expression)
	builder.token(.eof, 0)
	builder.complete(root_marker, .root)
	tree := builder.build('a+b+c')!
	builder.reset(.record)
	assert tree.root().kind == .root
	mut root := tree.root().children()
	outer := root.next()?
	assert outer.kind == .binary_expression
	assert outer.text() == 'a+b+c'
	mut children := outer.children()
	inner := children.next()?
	assert inner.kind == .binary_expression
	assert inner.text() == 'a+b'
	assert children.next()?.text() == '+'
	assert children.next()?.text() == 'c'
	assert children.next() == none
	assert root.next()?.token == .eof
	assert root.next() == none
}

fn test_significant_tokens_preserve_nested_ranges_and_copy_bytes() {
	mut builder := Builder{}
	builder.reserve(16)
	root := builder.start()
	name := builder.start()
	builder.token(.identifier, 1)
	builder.complete(name, .name)
	builder.token(.whitespace, 1)
	builder.token(.block_comment, '/*中*/'.len)
	builder.token(.whitespace, 1)
	builder.token(.plus, 1)
	builder.token(.whitespace, 1)
	builder.token(.identifier, 1)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	source := 'a /*中*/ + b'
	tree := builder.build(source)!
	mut direct := tree.root().children()
	assert direct.token()?.text() == '+'
	assert direct.token()?.text() == 'b'
	assert direct.token()?.token == .eof
	assert direct.token() == none
	mut walk := tree.walk()
	mut joined := strings.new_builder(source.len)
	expected := ['a', '+', 'b', '']
	for text in expected {
		token := walk.token()?
		assert token.text() == text
		assert token.matches(text)
		assert !token.matches(text + 'x')
		joined.write_string(token.borrowed_text())
	}
	assert walk.token() == none
	assert joined.str() == 'a+b'
	joined.write_string(tree.root().borrowed_text())
	assert joined.str() == source
	assert tree.root().matches(source)
	assert !tree.root().matches(source.replace('中', '文'))
	assert !tree.root().matches('')
}

fn test_child_prefix_stops_at_direct_boundary_without_changing_walks() {
	mut builder := Builder{}
	root_marker := builder.start()
	name_marker := builder.start()
	builder.complete(name_marker, .name)
	block_marker := builder.start()
	builder.complete(block_marker, .block)
	builder.token(.eof, 0)
	builder.complete(root_marker, .root)
	tree := builder.build('')!
	root := tree.root()
	mut prefix := root.prefix(.block)
	assert prefix.next()?.kind == .name
	assert prefix.next() == none
	mut all := root.prefix(.parameter)
	assert all.node()?.kind == .name
	assert all.node()?.kind == .block
	assert all.node() == none
	mut empty := root.prefix(.name)
	assert empty.next() == none
}

fn test_fragment_views_keep_global_positions_without_copying_nodes() {
	mut builder := Builder{}
	root := builder.start()
	name := builder.start()
	builder.token(.identifier, 4)
	builder.complete(name, .name)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	original := builder.build('name')!
	source := 'prefix name suffix'
	mapped := original.in_source(source, 7)!
	assert mapped.root().start == 7
	assert mapped.root().end == 11
	assert mapped.root().text() == 'name'
	storage := original.primary.block.entries.data
	assert mapped.primary.block.entries.data == storage
	mut walk := mapped.walk()
	assert walk.seek(.name)?.start == 7
	token := walk.token()?
	assert token.start == 7
	assert token.end == 11
	assert token.text() == 'name'
	assert original.root().start == 0
	assert original.source == 'name'
	for offset in [-1, 0, source.len] {
		original.in_source(source, offset) or { continue }
		assert false
	}
	mapped.root().children().replace('name', original.root()) or { return }
	assert false
}
