module syntax

import strings

fn test_trailing_trivia_borrows_only_contiguous_final_tokens() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .name },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .token, token: .whitespace, width: 1 },
		Event{ action: .token, token: .line_comment, width: 3 },
		Event{ action: .token, token: .whitespace, width: 1 },
		Event{ action: .finish },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	tree := Tree.build('x\n//d\n', events)!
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

fn test_forward_parents_build_relative_tree() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .name, parent: 3 },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .finish },
		Event{ action: .start, kind: .binary_expression },
		Event{ action: .token, token: .plus, width: 1 },
		Event{ action: .start, kind: .name },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .finish },
		Event{ action: .finish },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	tree := Tree.build('a+b', events)!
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
	mut nested := tree.walk()
	expected := [Kind.root, .binary_expression, .name, .name]
	for kind in expected {
		assert nested.node()?.kind == kind
	}
	assert nested.node() == none
	assert events[1].parent == 3
	assert Tree.build('a+b', events)!.root().text() == 'a+b'
}

fn test_empty_nodes_have_zero_width_and_no_children() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .missing },
		Event{ action: .finish },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	tree := Tree.build('', events)!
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

fn test_malformed_event_streams_are_rejected() {
	root := Event{ action: .start, kind: .root }
	finish := Event{ action: .finish }
	eof := Event{ action: .token, token: .eof }
	cases := [
		[]Event{},
		[Event{ action: .pending }],
		[finish],
		[eof],
		[Event{ action: .start, kind: .token }],
		[Event{ ...root, parent: -1 }],
		[Event{ ...root, parent: 100 }],
		[Event{ ...root, parent: 1 }, finish],
		[root, Event{ action: .token, token: .identifier, width: 0 }],
		[root, Event{ action: .token, token: .identifier, width: -1 }],
		[root, Event{ action: .token, token: .identifier, width: 2 }],
		[root, Event{ action: .token, token: .eof, width: 1 }],
		[root, eof, Event{ action: .token, token: .identifier, width: 1 }],
	]
	for events in cases {
		if _ := Tree.build('a', events) {
			assert false, '${events}'
		}
	}
}

fn test_incomplete_trees_and_forests_are_rejected() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	if _ := Tree.build('a', events) {
		assert false
	}
	if _ := Tree.build('', events[..2]) {
		assert false
	}
	mut forest := events.clone()
	forest << events
	if _ := Tree.build('', forest) {
		assert false
	}
}

fn test_missing_nodes_cannot_contain_children() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .missing },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
		Event{ action: .finish },
	]
	if _ := Tree.build('', events) {
		assert false
	}
}

fn test_chained_forward_parents_preserve_input_and_child_order() {
	mut events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .name, parent: 3 },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .finish },
		Event{ action: .start, kind: .binary_expression, parent: 6 },
		Event{ action: .token, token: .plus, width: 1 },
		Event{ action: .start, kind: .name },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .finish },
		Event{ action: .finish },
		Event{ action: .start, kind: .binary_expression },
		Event{ action: .token, token: .plus, width: 1 },
		Event{ action: .start, kind: .name },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .finish },
		Event{ action: .finish },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	before := events.clone()
	tree := Tree.build('a+b+c', events)!
	assert events == before
	events[0].kind = .error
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

fn test_forward_parent_cannot_be_claimed_twice() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .name, parent: 3 },
		Event{ action: .finish },
		Event{ action: .start, kind: .name, parent: 1 },
		Event{ action: .start, kind: .binary_expression },
		Event{ action: .finish },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	Tree.build('', events) or {
		assert err.msg() == 'invalid forward parent'
		return
	}
	assert false
}

fn test_significant_tokens_preserve_nested_ranges_and_copy_bytes() {
	mut builder := Builder.new(16)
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
		token.write_to(mut joined)
	}
	assert walk.token() == none
	assert joined.str() == 'a+b'
	tree.root().write_to(mut joined)
	assert joined.str() == source
	assert tree.root().matches(source)
	assert !tree.root().matches(source.replace('中', '文'))
	assert !tree.root().matches('')
}

fn test_child_prefix_stops_at_direct_boundary_without_changing_walks() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .name },
		Event{ action: .finish },
		Event{ action: .start, kind: .block },
		Event{ action: .finish },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	tree := Tree.build('', events)!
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
