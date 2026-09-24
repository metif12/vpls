module syntaxshape

import modules.syntax { Event, Kind, Tree }

fn test_shape_preserves_order_and_selects_text_without_tokens() {
	events := [
		Event{ action: .start, kind: .root },
		Event{ action: .start, kind: .name },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .token, token: .whitespace, width: 1 },
		Event{ action: .finish },
		Event{ action: .start, kind: .missing },
		Event{ action: .finish },
		Event{ action: .start, kind: .name },
		Event{ action: .token, token: .identifier, width: 1 },
		Event{ action: .finish },
		Event{ action: .token, token: .eof },
		Event{ action: .finish },
	]
	tree := Tree.build('a b', events)!
	shape := Shape.new(tree, [.name])
	assert shape.kinds == [Kind.name, .missing, .name]
	assert shape.texts[.name] == ['a', 'b']
	assert shape.texts.len == 1
	assert Shape.new(tree, []).texts.len == 0
	assert Shape.new(tree, [.missing]).texts[.missing] == ['']
}
