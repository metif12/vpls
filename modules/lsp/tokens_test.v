module lsp

import modules.testkit.tokens { SemanticTokens, TokenDelta }
import json2
import modules.analysis { Highlight, HighlightKind, HighlightModifiers }
import modules.hir { Span }
import modules.text { Encoding, Snapshot }

fn token_options() TokenOptions {
	capabilities := SemanticCapabilities{
		requests:  SemanticRequests{ full: '{"delta":true}', range: 'true' }
		types:     token_types.values()
		modifiers: ['declaration', 'readonly']
		formats:   ['relative']
	}
	return capabilities.options() or { panic(err) }
}

fn test_semantic_legend_negotiates_types_modifiers_and_request_forms() {
	input := '{"requests":{"full":{"delta":true},"range":{}},' +
		'"tokenTypes":["variable","unknown","keyword"],' +
		'"tokenModifiers":["readonly"],"formats":["relative"]}'
	capabilities := json2.decode[SemanticCapabilities](input, strict: true)!
	options := capabilities.options()!
	provider := options.provider?
	assert provider.full?.delta
	assert provider.range
	assert provider.legend.token_types == ['variable', 'keyword']
	assert provider.legend.token_modifiers == ['readonly']
	assert options.types[int(HighlightKind.structure)] == none
	assert options.masks[int(HighlightModifiers.declaration)] == 0
	assert options.masks[int(HighlightModifiers.readonly)] == 1
	formats := ['absolute']
	unsupported := SemanticCapabilities{ ...capabilities, formats: formats }
	assert unsupported.options()!.provider == none
}

fn test_semantic_encoder_splits_multiline_and_uses_negotiated_coordinates() {
	content := '/* 中😀\r\n\r\nend */ value'
	snapshot := Snapshot.new(content)!
	start := content.index('value')?
	comment := Highlight{ range: Span{0, start - 1}, kind: .comment }
	constant := Highlight{
		range:     Span{start, content.len}
		kind:      .variable
		modifiers: .declaration | .readonly
	}
	options := token_options()
	for encoding in [Encoding.utf8, .utf16, .utf32] {
		data := tokens.encode(options, [comment, constant], snapshot, encoding)!
		first := match encoding {
			.utf8 { u32(10) }
			.utf16 { 6 }
			.utf32 { 5 }
		}
		expected := [u32(0), 0, first, 12, 0, 2, 0, 6, 12, 0, 0, 7, 5, 6, 3]
		assert data == expected
	}
}

fn test_token_segments_skip_partial_crlf_and_empty_lines() {
	snapshot := Snapshot.new('a\r\n\r\nX')!
	options := token_options()
	for start in 1 .. 6 {
		tail := Highlight{ range: Span{start, 6}, kind: .variable }
		inferred := tokens.encode(options, [tail], snapshot, .utf16)!
		assert inferred == [u32(2), 0, 1, 6, 0]
	}
}

fn test_semantic_delta_reconstructs_insert_delete_change_and_identity() {
	cases := [
		[]u32{},
		[u32(0), 2, 3, 4, 0],
		[u32(0), 2, 4, 4, 0],
		[u32(0), 2, 3, 4, 0, 1, 1, 3, 2, 1],
	]
	for previous in cases {
		for current in cases {
			check_token_delta(previous, current)
		}
	}
}

fn check_token_delta(previous []u32, current []u32) {
	before := tokens.data(previous)
	after := tokens.data(current)
	delta := after.delta('b', before).decode[TokenDelta]() or { panic(err) }
	mut rebuilt := previous.clone()
	for edit in delta.edits {
		rebuilt.delete_many(edit.start, edit.delete_count)
		rebuilt.insert(edit.start, edit.data)
	}
	assert rebuilt == current
	assert delta.result_id == 'b'
	assert delta.edits.len == int(previous != current)
}

fn test_semantic_capability_shapes_and_invalid_encoded_ranges() {
	valid := [
		'true',
		'false',
		'{}',
		'{ "delta": false }',
		'{"_type":"extension","delta":true}',
	]
	for raw in valid {
		requests := SemanticRequests{ full: raw, range: '{ }' }
		capabilities := SemanticCapabilities{
			requests:  requests
			types:     []
			modifiers: []
			formats:   ['relative']
		}
		assert capabilities.options()!.provider?.range
	}
	for raw in ['1', '[]', '"true"', '{"delta":1}'] {
		input := '{"requests":{"full":${raw}},"tokenTypes":[],' +
			'"tokenModifiers":[],"formats":[]}'
		capabilities := json2.decode[SemanticCapabilities](input)!
		if _ := capabilities.options() {
			assert false, raw
		}
	}
	options := token_options()
	snapshot := Snapshot.new('x')!
	for span in [Span{-1, 1}, Span{0, 2}, Span{1, 0}] {
		highlight := Highlight{ range: span, kind: .variable }
		if _ := tokens.encode(options, [highlight], snapshot, .utf16) {
			assert false
		}
	}
}

fn test_semantic_range_capability_accepts_objects_and_rejects_other_values() {
	objects := [
		'{}',
		'{ }',
		'{"extension":{"value":[1,true]}}',
		'{"_type":"extension"}',
	]
	for raw in objects {
		requests := SemanticRequests{ range: raw }
		assert requests.ranged()!
	}
	for raw in ['[]', '1', '"true"', 'null'] {
		requests := SemanticRequests{ range: raw }
		requests.ranged() or { continue }
		assert false, raw
	}
}

fn test_encoded_token_reports_round_trip_all_decimal_widths() {
	values := [u32(0), 9, 10, 99, 100, 65536, max_u32]
	for id in ['', 'quoted "id"\n', '中'] {
		report := SemanticTokens{ result_id: id, data: values }
		encoded := tokens.data(report.data).full(report.result_id).to_json()
		assert json2.decode_standard[SemanticTokens](encoded)! == report
	}
	empty := SemanticTokens{}
	assert tokens.data(empty.data).full(none).to_json() == '{"data":[]}'
}

fn test_wire_delta_preserves_numeric_boundaries_and_minimal_edits() {
	cases := [
		[]u32{},
		[u32(1)],
		[u32(2), 1],
		[u32(11), 1],
		[u32(1), 11],
		[u32(12), 21],
		[u32(11), 21],
		[u32(1), 1, 11],
		[u32(0), max_u32],
	]
	for before in cases {
		for after in cases { check_minimal_edit(before, after)! }
	}
}

fn check_minimal_edit(before []u32, after []u32) ! {
	old := tokens.data(before)
	current := tokens.data(after)
	delta := current.delta('quoted "id"', old).decode[TokenDelta]()!
	assert delta.result_id == 'quoted "id"'
	assert delta.edits.len == int(before != after)
	if before == after { return }
	start, deleted, end := tokens.changed_numbers(before, after)
	edit := delta.edits[0]
	assert edit.start == start
	assert edit.delete_count == deleted
	assert edit.data == after[start..end]
}
