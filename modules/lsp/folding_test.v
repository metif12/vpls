module lsp

import json2

fn test_folding_capabilities_normalize_kinds_and_optional_limit() {
	defaults := FoldingCapabilities{}.options()!
	assert defaults.limit == -1
	assert !defaults.line_only
	assert defaults.kind('comment')? == 'comment'
	raw := '{"lineFoldingOnly":true,"rangeLimit":3,' +
		'"foldingRangeKind":{"valueSet":["comment","custom"]}}'
	capabilities := json2.decode[FoldingCapabilities](raw, strict: true)!
	options := capabilities.options()!
	assert options.limit == 3 && options.line_only
	assert options.kind('comment')? == 'comment'
	assert options.kind('region') == none
	assert options.kind('imports') == none
	assert options.kind('custom') == none
	assert FoldingOptions{}.kind('unknown') == none
}

fn test_folding_limit_requires_a_nonnegative_protocol_integer() {
	for limit in ['-1', '2147483648', 'true', '"1"', '1.5', 'null'] {
		raw := '{"rangeLimit":${limit}}'
		capabilities := json2.decode[FoldingCapabilities](raw, strict: true)!
		capabilities.options() or { continue }
		assert false, limit
	}
	zero := json2.decode[FoldingCapabilities]('{"rangeLimit":0}')!
	assert zero.options()!.limit == 0
}

fn test_folding_wire_omits_unavailable_characters_and_kinds() {
	line := FoldingRange{ start_line: 0, end_line: 2 }
	assert json2.encode(line) == '{"startLine":0,"endLine":2}'
	columns := FoldingRange{0, 2, 0, 0, 'region'}
	encoded := json2.encode(columns)
	assert encoded.contains('"startCharacter":0')
	assert encoded.contains('"endCharacter":0')
}

fn test_folding_capabilities_reject_incorrect_flag_and_kind_types() {
	invalid := [
		'{"lineFoldingOnly":"true"}',
		'{"lineFoldingOnly":1}',
		'{"foldingRangeKind":{"valueSet":[1]}}',
	]
	for source in invalid {
		json2.decode[FoldingCapabilities](source, strict: true) or { continue }
		assert false, source
	}
}
