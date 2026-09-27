module lsp

import modules.rpc { Integer }

const folding_kinds = {
	'region':  u8(1)
	'comment': 2
	'imports': 4
}

pub struct FoldingRangeParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
}

pub struct FoldingCapabilities {
	limit ?string @[json: 'rangeLimit'; raw]
pub:
	line_only bool          @[json: 'lineFoldingOnly']
	kinds     ?FoldingKinds @[json: 'foldingRangeKind']
}

pub struct FoldingKinds {
pub:
	value_set ?[]string @[json: 'valueSet']
}

pub struct FoldingOptions {
	kinds u8 = 7
pub:
	line_only bool
	limit     int = -1
}

pub fn (c FoldingCapabilities) options() !FoldingOptions {
	limit := if raw := c.limit { int(Integer.parse(raw)!) } else { -1 }
	if c.limit != none && limit < 0 {
		return error('folding rangeLimit must be nonnegative')
	}
	defaults := FoldingOptions{ line_only: c.line_only, limit: limit }
	kinds := c.kinds or { return defaults }
	values := kinds.value_set or { return defaults }
	mut selected := u8(0)
	for value in values {
		selected |= folding_kinds[value]
	}
	return FoldingOptions{selected, c.line_only, limit}
}

pub fn (o FoldingOptions) kind(value string) ?string {
	mask := folding_kinds[value]
	if o.kinds & mask == 0 {
		return none
	}
	return value
}

pub fn (o FoldingOptions) collect(mut items []FoldingRange,
	item FoldingRange) bool {
	if item.end_line <= item.start_line {
		return true
	}
	last := items.len - 1
	same_line := last >= 0 && items[last].start_line == item.start_line
	if o.line_only && same_line {
		previous := items[last]
		longer := item.end_line > previous.end_line
		items[last] = if longer { item } else { previous }
		return true
	}
	if o.limit >= 0 && items.len == o.limit {
		return false
	}
	items << FoldingRange{ ...item }
	return true
}

pub struct FoldingRange {
pub:
	start_line      int  @[json: 'startLine']
	end_line        int  @[json: 'endLine']
	start_character ?int @[json: 'startCharacter']
	end_character   ?int @[json: 'endCharacter']
	kind            ?string
}
