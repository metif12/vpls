module lsp

import modules.analysis { Highlight }
import modules.text { Position, PositionCursor, Range }

pub struct TokenEncoder {
	TokenWriter
	options TokenOptions
mut:
	cursor   PositionCursor
	previous Position
}

pub fn (mut e TokenEncoder) write(highlight Highlight) ! {
	kind := e.options.types[int(highlight.kind)] or { return }
	if kind < 0 {
		return
	}
	flags := e.options.masks[int(highlight.modifiers)]
	range := highlight.range
	mut start := range.start
	for {
		part, next := e.cursor.segment(start, range.end)!
		if part != none { e.segment(part, u32(kind), flags)! }
		if next >= range.end { return }
		start = next
	}
}

fn (mut e TokenEncoder) segment(range Range, kind u32, flags u32) ! {
	position := range.start
	line := position.line - e.previous.line
	column := if line == 0 {
		position.character - e.previous.character
	} else {
		position.character
	}
	length := range.end.character - position.character
	if line > max_i32 || column > max_i32 || length > max_i32 {
		return error('semantic token exceeds protocol integer range')
	}
	for value in [u32(line), u32(column), u32(length), kind, flags]! {
		e.number(value)
	}
	e.previous = position
}
