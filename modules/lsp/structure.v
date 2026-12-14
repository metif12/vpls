module lsp

import json2
import modules.rpc { Integer, ArrayOutput, Payload }
import modules.text { Range, Encoding }
import modules.analysis { FoldingKind, File }
import strings

pub struct FoldingCapabilities {
	limit ?string @[json: 'rangeLimit'; raw]
pub:
	line_only bool              @[json: 'lineFoldingOnly']
	kinds     ?ValueSet[string] @[json: 'foldingRangeKind']
}

pub fn (c FoldingCapabilities) options() !FoldingOptions {
	mut limit := ?int(none)
	if raw := c.limit {
		limit = Integer.unsigned(raw, 'folding rangeLimit')!
	}
	defaults := FoldingOptions{ line_only: c.line_only, limit: limit }
	kinds := c.kinds or { return defaults }
	values := kinds.value_set or { return defaults }
	mut mask := u8(0)
	for name in values {
		kind := FoldingKind.from(name) or { continue }
		mask |= u8(1) << u8(kind)
	}
	return FoldingOptions{mask, c.line_only, limit}
}

pub struct FoldingOptions {
	kinds u8 = max_u8
pub:
	line_only bool
	limit     ?int
}

pub fn (o FoldingOptions) kind(value FoldingKind) ?string {
	return if o.kinds & (u8(1) << u8(value)) == 0 { none } else { value.str() }
}

pub fn (o FoldingOptions) report(file &File, encoding Encoding) !Payload {
	limit := o.limit
	mut output := ArrayOutput{}
	if limit == ?int(0) { return output.finish() }
	mut count := 0
	mut pending := FoldingRange{}
	folds := file.folds()!
	capacity := int_min(limit or { folds.len }, folds.len)
	output.reserve[FoldingRange](capacity)
	units := if o.line_only { Encoding.utf8 } else { encoding }
	mut cursor := file.text.cursor(units)
	for fold in folds {
		start := cursor.advance(fold.start)!
		mut tail := cursor
		end := tail.advance(fold.end)!
		kind := o.kind(fold.kind)
		lines := o.line_only
		boundary := fold.kind == .region || end.character == 0
		trim := lines && (boundary || !fold.ends_line(file.text.content))
		first := if lines { none } else { ?int(start.character) }
		last := if lines { none } else { ?int(end.character) }
		stop := end.line - int(trim)
		item := FoldingRange{start.line, stop, first, last, kind}
		if item.end_line <= item.start_line { continue }
		same := count > 0 && pending.start_line == item.start_line
		merge := same && o.line_only
		if merge && item.end_line <= pending.end_line { continue }
		if !merge && limit == ?int(count) { break }
		if !merge && count > 0 { output.write(pending) }
		pending = item
		count += int(!merge)
	}
	if count > 0 { output.write(pending) }
	return output.finish()
}

pub struct FoldingRange {
pub:
	start_line      int  @[json: 'startLine']
	end_line        int  @[json: 'endLine']
	start_character ?int @[json: 'startCharacter']
	end_character   ?int @[json: 'endCharacter']
	kind            ?string
}

pub struct SelectionRangeParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	positions     []InputPosition    @[required]
}

pub fn (p SelectionRangeParams) report(file &File, units Encoding) !Payload {
	mut offsets := []int{cap: p.positions.len}
	for point in p.positions {
		offsets << point.offset(file.text, units)!
	}
	selected := file.selections(offsets)!
	mut ranges := []SelectionRange{cap: selected.ranges.len}
	mut cursor := file.text.cursor(units)
	for item in selected.ranges {
		range := cursor.range_at(item.start, item.end)!
		ranges << SelectionRange{range, item.parent}
	}
	return Payload.from(SelectionRanges{ranges, selected.leaves})
}

pub struct SelectionRange {
pub:
	range  Range
	parent ?int
}

pub struct SelectionRanges {
pub:
	ranges []SelectionRange
	leaves []int
}

pub fn (s SelectionRanges) to_json() string {
	mut output := strings.new_builder(256)
	output.write_u8(`[`)
	for index, leaf in s.leaves {
		if index > 0 {
			output.write_u8(`,`)
		}
		s.write(mut output, leaf)
	}
	output.write_u8(`]`)
	return output.str()
}

fn (s SelectionRanges) write(mut output strings.Builder, leaf int) {
	mut index := leaf
	mut depth := 0
	for {
		item := s.ranges[index]
		output.write_string('{"range":')
		json2.encode_append(item.range, mut output)
		depth++
		index = item.parent or { break }
		output.write_string(',"parent":')
	}
	for _ in 0 .. depth {
		output.write_u8(`}`)
	}
}
