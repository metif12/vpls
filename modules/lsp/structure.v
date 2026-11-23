module lsp

import json2
import modules.rpc { Integer }
import modules.text { Range }
import modules.analysis { FoldingKind }
import strings

pub type FoldingRangeParams = DocumentParams

pub struct FoldingCapabilities {
	limit ?string @[json: 'rangeLimit'; raw]
pub:
	line_only bool              @[json: 'lineFoldingOnly']
	kinds     ?ValueSet[string] @[json: 'foldingRangeKind']
}

pub fn (c FoldingCapabilities) options() !FoldingOptions {
	limit := if raw := c.limit { int(Integer.parse(raw)!) } else { -1 }
	if c.limit != none && limit < 0 {
		return error('folding rangeLimit must be nonnegative')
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
	limit     int = -1
}

pub fn (o FoldingOptions) kind(value FoldingKind) ?string {
	return if o.kinds & (u8(1) << u8(value)) == 0 { none } else { value.str() }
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

pub struct SelectionRange {
pub:
	range  Range
	parent int = -1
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
	for index >= 0 {
		item := s.ranges[index]
		output.write_string('{"range":')
		json2.encode_append(item.range, mut output)
		index = item.parent
		depth++
		if index >= 0 {
			output.write_string(',"parent":')
		}
	}
	for _ in 0 .. depth {
		output.write_u8(`}`)
	}
}
