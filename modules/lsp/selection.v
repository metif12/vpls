module lsp

import modules.text { Range }
import json2
import strings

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
	if s.leaves.len == 0 {
		return '[]'
	}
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
		output.write_string(json2.encode(item.range))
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
