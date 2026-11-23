module syntax

import modules.syntax { Builder, Kind }

fn test_shape_preserves_order_and_selects_text_without_tokens() {
	mut builder := Builder{}
	root_marker := builder.start()
	name_marker := builder.start()
	builder.token(.identifier, 1)
	builder.token(.whitespace, 1)
	builder.complete(name_marker, .name)
	missing_marker := builder.start()
	builder.complete(missing_marker, .missing)
	name_marker_2 := builder.start()
	builder.token(.identifier, 1)
	builder.complete(name_marker_2, .name)
	builder.token(.eof, 0)
	builder.complete(root_marker, .root)
	tree := builder.build('a b')!
	shape := Shape.new(tree, [.name])
	assert shape.kinds == [Kind.name, .missing, .name]
	assert shape.texts[.name] == ['a', 'b']
	assert shape.texts.len == 1
	assert Shape.new(tree, []).texts.len == 0
	assert Shape.new(tree, [.missing]).texts[.missing] == ['']
}
