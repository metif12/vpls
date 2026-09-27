module ast

import modules.syntax { Element, Walk }

@[noinit]
pub struct Children[T] {
mut:
	walk Walk
}

pub fn Children.new[T](parent Element) Children[T] {
	return Children[T]{parent.children()}
}

pub fn (mut c Children[T]) next() ?T {
	for {
		node := c.walk.next() or { return none }
		view := T.cast(node) or { continue }
		return view
	}
}
