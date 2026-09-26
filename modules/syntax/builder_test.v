module syntax

fn test_builder_handles_survive_growth_and_insertions() {
	mut builder := Builder.new(1)
	root := builder.start()
	name := builder.start()
	builder.token(.identifier, 1)
	left := builder.complete(name, .name)
	for _ in 0 .. 1000 {
		builder.complete(builder.start(), .missing)
	}
	outer := builder.precede(left)
	builder.rename(left, .named_type)
	assert builder.kind(left) == .named_type
	assert builder.first_token(left) == .identifier
	builder.complete(outer, .group_expression)
	builder.token(.eof, 0)
	builder.complete(root, .root)
	tree := builder.build('x')!
	assert tree.root().end == 1
	mut children := tree.root().children()
	group := children.next()?
	assert group.kind == .group_expression
	mut members := group.children()
	assert members.next()?.kind == .named_type
}
