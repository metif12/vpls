module lsp

import modules.text { Position, Range }
import json2

fn test_selection_encoding_preserves_order_and_parent_chains() {
	outer := Range{Position{0, 0}, Position{2, 1}}
	inner := Range{Position{1, 2}, Position{1, 5}}
	ranges := [SelectionRange{outer, none}, SelectionRange{inner, 0}]
	response := SelectionRanges{ranges, [1, 0, 1]}
	root := '{"range":${json2.encode(outer)}}'
	child := '{"range":${json2.encode(inner)},"parent":${root}}'
	assert response.to_json() == '[${child},${root},${child}]'
	assert SelectionRanges{}.to_json() == '[]'
}

fn test_deep_selection_encoding_does_not_recurse() {
	mut ranges := []SelectionRange{cap: 10000}
	mut parent := ?int(none)
	for index in 0 .. 10000 {
		range := Range{Position{0, index}, Position{1, 10000 - index}}
		ranges << SelectionRange{range, parent}
		parent = index
	}
	response := SelectionRanges{ranges, [ranges.len - 1]}
	encoded := response.to_json()
	assert encoded.count('"range":') == 10000
	assert encoded.count('"parent":') == 9999
	assert encoded.ends_with('}'.repeat(10000) + ']')
}

fn test_selection_positions_require_structural_and_integer_validity() {
	invalid := [
		'',
		',"positions":null',
		',"positions":{}',
		',"positions":[{}]',
		',"positions":[{"line":0,"character":null}]',
		',"positions":[{"line":false,"character":0}]',
		',"positions":[{"line":"0","character":0}]',
		',"positions":[{"line":0.5,"character":0}]',
		',"positions":[{"line":-1,"character":0}]',
		',"positions":[{"line":0,"character":2147483648}]',
	]
	for fields in invalid {
		source := '{"textDocument":{"uri":"untitled:x"}${fields}}'
		params := json2.decode[SelectionRangeParams](source, strict: true) or {
			continue
		}
		assert params.positions.len == 1
		params.positions[0].position() or { continue }
		assert false, source
	}
}
