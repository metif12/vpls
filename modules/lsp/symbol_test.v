module lsp

import json2

fn test_symbol_kind_negotiation() {
	defaults := SymbolCapabilities{}.options()
	assert defaults.kind(23, 5) == 5
	assert defaults.kind(22, 14) == 14
	for values, expected in {
		'[23,5]':                                       23
		'[5]':                                          5
		'[8]':                                          8
		'[26]':                                         26
		'[]':                                           0
		'[999]':                                        0
		'[0,-1,27,32,64,2147483647,-2147483648]':       0
		'[0,-1,27,32,64,2147483647,-2147483648,23,23]': 23
	} {
		raw := '{"symbolKind":{"valueSet":${values}}}'
		caps := json2.decode[SymbolCapabilities](raw, strict: true)!
		assert caps.options().kind(23, 5) == expected
	}
}

fn test_symbol_kind_preference_order_and_invalid_candidates() {
	raw := '{"symbolKind":{"valueSet":[5,23]}}'
	caps := json2.decode[SymbolCapabilities](raw, strict: true)!
	options := caps.options()
	for candidates, expected in {
		'[23,5]':                   23
		'[5,23]':                   5
		'[23,23]':                  23
		'[8,23]':                   23
		'[8,8]':                    5
		'[0,23]':                   23
		'[23,0]':                   23
		'[0,0]':                    5
		'[-1,23]':                  23
		'[27,23]':                  23
		'[32,64]':                  5
		'[2147483647,-2147483648]': 5
	} {
		values := json2.decode[[]int](candidates)!
		assert options.kind(values[0], values[1]) == expected
	}
}

fn test_hierarchical_symbols_encode_preorder_and_escape_names() {
	names := ['Root', 'child', 'grand', 'sibling', '中😀"\\']
	parents := [-1, 0, 1, 0, -1]
	mut items := []DocumentSymbol{}
	for index, name in names {
		items << DocumentSymbol{ name: name, kind: 5, parent: parents[index] }
	}
	encoded := json2.encode(DocumentSymbols{items})
	assert !encoded.contains('parent')
	decoded := json2.decode[[]json2.Any](encoded)!
	assert decoded.len == 2
	root := decoded[0] as map[string]json2.Any
	assert 'selectionRange' in root
	assert 'selection_range' !in root
	children := root['children']! as []json2.Any
	assert children.len == 2
	child := children[0] as map[string]json2.Any
	grandchildren := child['children']! as []json2.Any
	assert grandchildren.len == 1
	grand := grandchildren[0] as map[string]json2.Any
	assert grand['name']! as string == 'grand'
	assert 'children' !in grand
	sibling := children[1] as map[string]json2.Any
	assert sibling['name']! as string == 'sibling'
	last := decoded[1] as map[string]json2.Any
	assert last['name']! as string == names.last()
	assert json2.encode(DocumentSymbols{}) == '[]'
}

fn test_deep_symbol_serialization_does_not_recurse() {
	depth := 10000
	mut items := []DocumentSymbol{cap: depth}
	for index in 0 .. depth {
		items << DocumentSymbol{ name: 'n', kind: 8, parent: index - 1 }
	}
	encoded := json2.encode(DocumentSymbols{items})
	assert encoded.count('"children":[') == depth - 1
	assert encoded.count('"name":"n"') == depth
	assert encoded.count('{') == encoded.count('}')
	assert encoded.count('[') == encoded.count(']')
	assert encoded.ends_with('}]'.repeat(depth))
}
