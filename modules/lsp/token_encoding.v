module lsp

import modules.analysis { Highlight }
import modules.text { Position, PositionCursor, Snapshot, Encoding }

struct TokenEncoder {
	options TokenOptions
	text    string
mut:
	cursor   PositionCursor
	previous Position
	data     []u32
}

pub fn (o TokenOptions) encode(highlights []Highlight,
	snapshot &Snapshot, encoding Encoding) ![]u32 {
	mut encoder := TokenEncoder{
		options: o
		text:    snapshot.content
		cursor:  snapshot.cursor(encoding)
		data:    []u32{cap: highlights.len * 5}
	}
	for highlight in highlights {
		encoder.highlight(highlight)!
	}
	return encoder.data
}

fn (mut e TokenEncoder) highlight(highlight Highlight) ! {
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
	e.data << u32(line)
	e.data << u32(column)
	e.data << u32(length)
	e.data << kind
	e.data << flags
	e.previous = position
}
