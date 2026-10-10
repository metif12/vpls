module syntax

import modules.lexer

pub enum Action as u8 {
	pending
	start
	finish
	token
}

pub struct Event {
pub mut:
	action Action
	kind   Kind
	token  lexer.Kind
	width  int
	parent int
}

struct Open {
	index  int
	offset int
}

struct Sink {
	source string
mut:
	entries []Entry
	stack   []Open
	offset  int
	eof     bool
	claimed []bool
	parents []Kind
}

pub fn Tree.build(source string, events []Event) !&Tree {
	mut sink := Sink{
		source:  source
		entries: []Entry{cap: events.len}
		claimed: []bool{len: events.len}
	}
	for index, event in events {
		if sink.claimed[index] {
			continue
		}
		match event.action {
			.start { sink.starts(events, index)! }
			.finish { sink.close()! }
			.token { sink.token(event)! }
			.pending { return error('uncompleted marker') }
		}
	}
	if sink.stack.len != 0 || sink.entries.len == 0 {
		return error('unbalanced tree')
	}
	if sink.offset != source.len || !sink.eof {
		return error('tree does not cover source')
	}
	return Tree.from(sink.entries, source)
}

fn (mut s Sink) starts(events []Event, index int) ! {
	mut current := events[index]
	if current.parent == 0 {
		return s.open(current.kind)
	}
	s.parents.clear()
	mut cursor := index
	for {
		if current.action != .start || s.claimed[cursor] {
			return error('invalid forward parent')
		}
		s.claimed[cursor] = true
		s.parents << current.kind
		if current.parent == 0 {
			break
		}
		if current.parent < 0 || current.parent >= events.len - cursor {
			return error('forward parent outside events')
		}
		cursor += current.parent
		current = events[cursor]
	}
	for parent := s.parents.len - 1; parent >= 0; parent-- {
		s.open(s.parents[parent])!
	}
}

fn (mut s Sink) open(kind Kind) ! {
	if kind == .token || (s.stack.len == 0 && s.entries.len > 0) {
		return error('invalid root or node kind')
	}
	s.stack << Open{s.entries.len, s.offset}
	s.entries << Entry{ kind: kind }
}

fn (mut s Sink) close() ! {
	if s.stack.len == 0 {
		return error('finish without start')
	}
	open := s.stack.pop()
	mut entry := &s.entries[open.index]
	if entry.kind == .missing && s.entries.len != open.index + 1 {
		return error('missing node has children')
	}
	entry.width = s.offset - open.offset
	entry.next = s.entries.len - open.index
}

fn (mut s Sink) token(event Event) ! {
	if s.stack.len == 0 || s.eof {
		return error('token outside root or after EOF')
	}
	if event.width < 0 || event.width > s.source.len - s.offset {
		return error('token width outside source')
	}
	if (event.token == .eof) != (event.width == 0) {
		return error('invalid token width')
	}
	s.eof = event.token == .eof
	s.entries << Entry{.token, event.token, event.width, 1}
	s.offset += event.width
}
