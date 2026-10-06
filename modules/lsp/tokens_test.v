module lsp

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
	assert options.types[int(HighlightKind.structure)] == -1
	assert options.declaration == 0
	assert options.readonly == 1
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
		data := options.encode([comment, constant], snapshot, encoding)!
		first := match encoding {
			.utf8 { u32(10) }
			.utf16 { 6 }
			.utf32 { 5 }
		}
		expected := [u32(0), 0, first, 12, 0, 2, 0, 6, 12, 0, 0, 7, 5, 6, 3]
		assert data == expected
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
	delta := TokenDelta.between('b', previous, current)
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
	valid := ['true', 'false', '{}', '{ "delta": false }']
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
		if _ := options.encode([highlight], snapshot, .utf16) {
			assert false
		}
	}
}

fn test_semantic_range_capability_accepts_objects_and_rejects_other_values() {
	objects := ['{}', '{ }', '{"extension":{"value":[1,true]}}']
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
