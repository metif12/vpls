module syntax

import modules.lexer

fn forward_names(mut builder Builder, count int) !&Tree {
	builder.reset(.record)
	root := builder.start()
	for _ in 0 .. count {
		marker := builder.start()
		builder.token(.identifier, 1)
		name := builder.complete(marker, .name)
		parent := builder.precede(name)
		builder.complete(parent, .group_expression)
	}
	builder.token(.eof, 0)
	builder.complete(root, .root)
	return builder.build('x'.repeat(count))
}

fn test_builder_reuse_keeps_outputs_independent_after_failure() {
	mut builder := Builder{}
	builder.reserve(1)
	first := forward_names(mut builder, 1) or { panic('first: ${err}') }
	builder.reserve(32 * 1024)
	expanded := forward_names(mut builder, 2048) or { panic('grown: ${err}') }
	if _ := builder.build('x') {
		assert false
	}
	last := forward_names(mut builder, 2) or { panic('after failure: ${err}') }
	assert first.root().text() == 'x'
	assert first.len() == 5
	assert expanded.root().text() == 'x'.repeat(2048)
	assert expanded.len() == 6146
	assert last.root().text() == 'xx'
	assert last.len() == 8
}

fn test_builder_handles_survive_growth_and_insertions() {
	mut builder := Builder{}
	builder.reserve(1)
	root := builder.start()
	name := builder.start()
	builder.token(.identifier, 1)
	left := builder.complete(name, .name)
	for _ in 0 .. 1000 {
		builder.complete(builder.start(), .missing)
	}
	outer := builder.precede(left)
	builder.complete(outer, .group_expression)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	tree := builder.build('x')!
	assert tree.primary.block.entries.cap == tree.len()
	assert tree.root().end == 1
	mut children := tree.root().children()
	group := children.next()?
	assert group.kind == .group_expression
	mut members := group.children()
	assert members.next()?.kind == left.kind
}

fn test_unparsed_body_is_a_non_token_leaf_with_exact_width() {
	mut builder := Builder{}
	builder.reserve(8)
	root := builder.start()
	block := builder.start()
	builder.token(.left_brace, 1)
	builder.unparsed_body(3)
	builder.token(.right_brace, 1)
	builder.complete(block, .block)
	builder.token(.identifier, 4)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	tree := builder.build('{x+y}tail')!
	mut walk := tree.walk()
	opaque := walk.seek(.unparsed_body)?
	assert opaque.text() == 'x+y'
	mut children := opaque.children()
	assert children.next() == none
	closing := walk.next()?
	assert closing.start == 4
	assert closing.text() == '}'
	tail := walk.next()?
	assert tail.start == 5
	assert tail.text() == 'tail'
}

fn test_eliding_a_body_discards_only_its_packed_overflow() {
	width := int(compact_limit) + 1
	mut builder := Builder{}
	builder.token(.identifier, width)
	body := builder.mark_body()
	node := builder.start()
	builder.token(.identifier, width)
	builder.complete(node, .name)
	builder.elide(body)
	prefix := NativeEntry{.token, .identifier, width, 1}
	opaque := NativeEntry{.unparsed_body, .eof, width, 1}
	assert builder.entries.overflow == [prefix, opaque]
	assert builder.entries.entries.len == 2
	assert builder.entries.at(0) == prefix
	assert builder.entries.at(1) == opaque
}

fn test_unparsed_body_requires_block_parent_and_leaf_construction() {
	mut builder := Builder{}
	builder.reserve(4)
	root := builder.start()
	builder.unparsed_body(1)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	if _ := builder.build('x') {
		assert false
	}
	mut invalid := Builder{}
	invalid.reserve(4)
	container := invalid.start()
	leaf := invalid.start()
	invalid.complete(leaf, .unparsed_body)
	invalid.token(.eof, 0)
	invalid.complete(container, .root)
	if _ := invalid.build('') {
		assert false
	}
}

fn test_packed_entries_preserve_bounds_and_sparse_overflow() {
	limit := int(compact_limit)
	widths := [0, limit, limit + 1, -1, max_int]
	mut entries := []NativeEntry{}
	for width in widths {
		entries << NativeEntry{ kind: .root, width: width, next: 1 }
		entries << NativeEntry{ kind: .name, width: 1, next: width }
	}
	mut block := Packed{}
	for entry in entries { block.append(entry) }
	assert block.entries.len == entries.len
	assert block.overflow.len == 6
	for index, entry in entries {
		assert block.at(index) == entry
	}
}

fn test_packed_entries_preserve_tags_widths_and_subtree_limits() {
	limit := int(compact_limit)
	$for value in Kind.values {
		kind := Kind(value.value)
		entry := NativeEntry{ kind: kind, width: limit, next: 123456 }
		packed, fits := entry.encode()
		assert fits
		assert NativeEntry.decode(packed) == entry
	}
	$for value in lexer.Kind.values {
		token := lexer.Kind(value.value)
		entry := NativeEntry{.token, token, limit, limit}
		packed, fits := entry.encode()
		assert fits
		assert NativeEntry.decode(packed) == entry
	}
}

fn test_builder_spills_only_entries_larger_than_packed_width() {
	length := int(compact_limit) + 1
	source := 'x'.repeat(length)
	mut builder := Builder{}
	builder.reserve(4)
	root := builder.start()
	builder.token(.identifier, length)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	tree := builder.build(source)!
	assert tree.primary.block.entries.len == tree.len()
	assert tree.primary.block.overflow.len == 2
	assert tree.root().end == length
	assert tree.entry(1).width == length
}

fn test_builder_rejects_unclosed_markers_forests_and_invalid_leaves() {
	mut builder := Builder{}
	if _ := builder.build('') {
		assert false
	}
	root := builder.start()
	builder.token(.eof, 0)
	if _ := builder.build('') {
		assert false
	}
	builder.complete(root, .root)
	if _ := builder.build('x') {
		assert false
	}
	builder.complete(builder.start(), .root)
	if _ := builder.build('') {
		assert false
	}
	for width in [-1, 0, 2] {
		builder.reset(.record)
		marker := builder.start()
		builder.token(.identifier, width)
		builder.token(.eof, 0)
		builder.complete(marker, .root)
		if _ := builder.build('x') {
			assert false
		}
	}
	builder.reset(.record)
	outer := builder.start()
	missing := builder.start()
	builder.token(.eof, 0)
	builder.complete(missing, .missing)
	builder.complete(outer, .root)
	if _ := builder.build('') {
		assert false
	}
}

fn test_initial_reservation_preserves_open_markers_without_rounding_storage() {
	mut builder := Builder{}
	root := builder.start()
	builder.reserve(4097)
	assert builder.capacity() == 4097 * sizeof(u64)
	builder.token(.identifier, 1)
	builder.reserve(8195)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	tree := builder.build('x')!
	assert tree.root().text() == 'x'
	assert builder.entries.entries.cap >= 8195
}
