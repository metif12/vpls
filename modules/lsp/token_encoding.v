module lsp

import modules.analysis { Highlight }
import modules.text { Position, PositionCursor }

pub struct TokenEncoder {
	TokenWriter
	options TokenOptions
	text    string
mut:
	cursor   PositionCursor
	previous Position
}

pub fn (mut e TokenEncoder) write(highlight Highlight) ! {
	kind := e.options.types[int(highlight.kind)] or { return }
	if kind < 0 {
		return
	}
	mut flags := u32(0)
	if highlight.modifiers.has(.declaration) {
		flags |= e.options.declaration
	}
	if highlight.modifiers.has(.readonly) {
		flags |= e.options.readonly
	}
	range := highlight.range
	if range.start < 0 || range.end > e.text.len || range.start > range.end {
		return error('invalid semantic token range')
	}
	mut start := range.start
	for start < highlight.range.end {
		mut end := start
		for end < highlight.range.end && e.text[end] !in [`\r`, `\n`] {
			end++
		}
		e.segment(start, end, u32(kind), flags)!
		start = end
		for start < highlight.range.end && e.text[start] in [`\r`, `\n`] {
			start++
		}
	}
}

fn (mut e TokenEncoder) segment(start int, end int, kind u32, flags u32) ! {
	if start == end {
		return
	}
	position := e.cursor.advance(start)!
	finish := e.cursor.advance(end)!
	line := position.line - e.previous.line
	column := if line == 0 {
		position.character - e.previous.character
	} else {
		position.character
	}
	length := finish.character - position.character
	if line > max_i32 || column > max_i32 || length > max_i32 {
		return error('semantic token exceeds protocol integer range')
	}
	for value in [u32(line), u32(column), u32(length), kind, flags]! {
		e.number(value)
	}
	e.previous = position
}
