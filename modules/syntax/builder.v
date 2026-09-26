module syntax

import modules.lexer

@[noinit]
pub struct Marker {
	index int @[required]
}

@[noinit]
pub struct Completed {
	index int @[required]
}

pub struct Builder {
mut:
	events []Event
}

pub fn Builder.new(capacity int) Builder {
	return Builder{ events: []Event{cap: capacity} }
}

pub fn (mut b Builder) start() Marker {
	index := b.events.len
	b.events << Event{ action: .pending }
	return Marker{index}
}

pub fn (mut b Builder) complete(marker Marker, kind Kind) Completed {
	assert b.events[marker.index].action == .pending
	b.events[marker.index].action = .start
	b.events[marker.index].kind = kind
	b.events << Event{ action: .finish }
	return Completed{marker.index}
}

pub fn (mut b Builder) precede(left Completed) Marker {
	assert b.events[left.index].parent == 0
	marker := b.start()
	b.events[left.index].parent = marker.index - left.index
	return marker
}

pub fn (b &Builder) kind(node Completed) Kind {
	return b.events[node.index].kind
}

pub fn (b &Builder) first_token(node Completed) lexer.Kind {
	return b.events[node.index + 1].token
}

pub fn (mut b Builder) rename(node Completed, kind Kind) {
	b.events[node.index].kind = kind
}

pub fn (mut b Builder) token(kind lexer.Kind, width int) {
	b.events << Event{ action: .token, token: kind, width: width }
}

pub fn (b &Builder) build(source string) !&Tree {
	return Tree.build(source, b.events)
}
