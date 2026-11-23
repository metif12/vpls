module hir

import modules.ast
import modules.parser { EntryPoint }

fn test_type_shapes_preserve_layers_and_reject_unknown_heads() {
	forms := {
		'Row':                   ''
		'&api.Row[T]':           'reference'
		'&&Row':                 'reference,reference'
		'[]&Row':                'array,reference'
		'[3][]Row':              'fixed_array,array'
		'map[int]?[]Row':        'map,optional,array'
		'!map[string][size]Row': 'fallible,map,fixed_array'
		'chan Row':              'unknown'
		'fn () Row':             'unknown'
		'(Row, Row)':            'unknown'
	}
	for content, expected in forms {
		parsed := EntryPoint.type_expression.source(content)!
		mut children := parsed.tree.root().children()
		typ := ast.TypeRef.cast(children.node()?)?
		shaped := ShapedType.lower(typ, .nominal) or {
			assert expected == 'unknown', content
			continue
		}
		mut actual := []string{}
		for layer in shaped.shape.layers.items {
			actual << layer.str()
		}
		assert actual.join(',') == expected, content
	}
}

fn test_shape_projections_are_immutable_and_validate_each_layer() {
	layers := [TypeLayer.optional, .array, .reference, .map, .fallible]
	shape := TypeShape.from(layers)
	assert shape.project(.index) == none
	assert shape.project(.result) == none
	sequence := shape.project(.option)?
	assert sequence.head() == .array
	pointer := sequence.project(.index)?
	assert pointer.head() == .reference
	mapped := pointer.project(.dereference)?
	assert mapped.head() == .map
	fallible := mapped.project(.index)?
	assert fallible.head() == .fallible
	assert fallible.project(.option) == none
	nominal := fallible.project(.result)?
	assert nominal.head() == .nominal
	assert nominal.project(.dereference) == none
	address := sequence.project(.address)?.project(.address)?
	assert address.project(.dereference)?.dereferenced() == sequence
	assert address.project(.index)? == address.project(.dereference)?
	assert address.project(.checked_index)? == address.project(.index)?
	assert sequence.project(.address)?.project(.index)? == pointer
	assert shape.layers.items == layers
	assert shape.cursor == 0
}

fn test_alias_hints_keep_shape_and_reject_unresolved_representations() {
	forms := {
		'Row':             ''
		'api.Row':         ''
		'&Row':            'reference'
		'[]Row':           'array'
		'[3]Row':          'fixed_array'
		'map[string]?Row': 'map,optional'
		'!Row':            'unknown'
		'Box[int]':        'unknown'
		'Row | Other':     'unknown'
		'fn () Row':       'unknown'
	}
	for form, expected in forms {
		parsed := EntryPoint.file.source('type Alias = ${form}')!
		assert parsed.diagnostics.len == 0
		surface := Surface.lower(parsed.tree)
		hint := surface.items[0].typ or {
			assert expected == 'unknown', form
			continue
		}
		mut layers := []string{}
		for layer in hint.shape.layers.items {
			layers << layer.str()
		}
		assert layers.join(',') == expected, form
		assert hint.name == 'Row'
		assert hint.qualifier == if form == 'api.Row' { 'api' } else { '' }
	}
}

fn test_embedded_names_and_hints_preserve_terminal_source_positions() {
	forms := {
		'Row':          'nominal'
		'api.Row':      'nominal'
		'&api.Row':     'reference'
		'&&Row':        'reference'
		'api.Row[int]': 'unknown'
	}
	for form, head in forms {
		content := 'struct Outer { ' + form + ' }'
		parsed := EntryPoint.file.source(content)!
		assert parsed.diagnostics.len == 0, form
		surface := Surface.lower(parsed.tree)
		slot := surface.items.len - 1
		item := surface.items[slot]
		assert item.kind == .embedded_type
		assert item.names == ['Row']
		origin := surface.origins[slot].selections(.declaration)[0]
		assert origin.start == content.index('Row')?
		assert content[origin.start..origin.end] == 'Row'
		hint := surface.items[slot].typ or {
			assert head == 'unknown', form
			continue
		}
		assert hint.name == 'Row'
		assert hint.shape.head().str() == head
	}
}
