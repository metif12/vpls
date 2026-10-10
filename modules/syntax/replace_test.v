module syntax

fn names_tree(count int, width int) &Tree {
	mut builder := Builder.new(count * 4)
	root := builder.start()
	for _ in 0 .. count {
		name := builder.start()
		builder.token(.identifier, width)
		builder.complete(name, .name)
	}
	builder.token(.eof, 0)
	builder.complete(root, .root)
	return builder.build('x'.repeat(count * width)) or { panic(err) }
}

fn test_replacement_shares_unaffected_storage_and_keeps_old_tree() {
	before := names_tree(1000, 1)
	fragment := names_tree(1, 2)
	mut items := before.root().children()
	items.next()?
	target := items.next()?
	replacement := fragment.root().lookup(.name)?
	region := Walk.single(target)
	after := region.replace('x'.repeat(1001), replacement)!
	assert before.root().end == 1000
	assert after.root().end == 1001
	original := before.primary.block
	assert after.primary.block.data == original.data
	assert after.primary.offset > 0
	mut current := after.root().children()
	assert current.next()?.end == 1
	assert current.next()?.end == 3
	assert current.next()?.end == 4
	assert after.len() == before.len()
}

fn test_repeated_replacement_compacts_without_retaining_history() {
	mut tree := names_tree(128, 1)
	fragment := names_tree(1, 2)
	replacement := fragment.root().lookup(.name)?
	for slot in 0 .. 128 {
		index := 1 + slot * 2
		region := Walk{ tree: tree, index: index, end: index + 2 }
		tree = region.replace('x'.repeat(129 + slot), replacement)!
		tree.assert_storage_bound()
	}
	assert *tree == *names_tree(128, 2)
}

fn (t &Tree) assert_storage_bound() {
	mut segments := [t.primary]
	segments << t.tail
	mut blocks := map[voidptr]bool{}
	mut retained := 0
	for segment in segments {
		if segment.block.data in blocks { continue }
		blocks[segment.block.data] = true
		retained += segment.block.cap
	}
	assert retained <= t.len() * 2
}

fn test_tail_replacement_preserves_exactly_one_eof_and_shared_prefix() {
	before := names_tree(100, 1)
	fragment := names_tree(3, 1)
	mut region := before.root().children()
	for _ in 0 .. 98 { region.next()? }
	after := region.replace('x'.repeat(101), fragment.root())!
	assert *after == *names_tree(101, 1)
	assert *before == *names_tree(100, 1)
	first := before.root().lookup(.name)?
	last := after.root().lookup(.name)?
	assert first.same_syntax(last)
	assert !first.same_syntax(names_tree(1, 2).root().lookup(.name)?)
	if _ := region.replace('x'.repeat(99), first) {
		assert false
	}
}

fn test_repeated_tail_replacement_bounds_retained_storage() {
	mut tree := names_tree(128, 1)
	original := tree
	fragments := [names_tree(1, 1), names_tree(2, 1)]
	for revision in 0 .. 1000 {
		mut region := tree.root().children()
		for _ in 0 .. 127 { region.next()? }
		variant := revision % 2
		source := 'x'.repeat(128 + variant)
		tree = region.replace(source, fragments[variant].root())!
		tree.assert_storage_bound()
		assert *tree == *names_tree(128 + variant, 1)
	}
	assert *original == *names_tree(128, 1)
}
