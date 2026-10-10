module hir

import modules.ast { Children }
import modules.lexer { Lexed }
import modules.parser { Parse }

fn type_refs(source string) TypeRefs {
	parsed := Parse.type_expression(Lexed.new(source)) or { panic(err) }
	mut roots := Children.new[ast.TypeRef](parsed.tree.root())
	return TypeRefs.lower(roots.next() or { panic('no type root: ${source}') })
}

fn type_operands(refs TypeRefs, id TypeId) []TypeOperand {
	mut operands := []TypeOperand{}
	for operand in refs.operands(id) {
		operands << operand
	}
	return operands
}

fn test_type_forms_lower_into_distinct_compact_nodes() {
	cases := {
		'int':                TypeKind.named
		'pkg.Type':           .named
		'Box[int]':           .application
		'&int':               .reference
		'&&int':              .reference
		'?int':               .optional
		'!int':               .fallible
		'shared []int':       .modified
		'...int':             .variadic
		'^a int':             .lifetime
		'[]int':              .array
		'[n + 1]int':         .fixed_array
		'map[string]int':     .map
		'chan int':           .channel
		'thread int':         .thread
		'(int, string)':      .parenthesized
		'fn(int) string':     .function
		'typeof(value).elem': .type_query
		'struct { x int }':   .structure
		'union { x int }':    .union_shape
	}
	for source, expected in cases {
		refs := type_refs(source)
		assert refs.get(refs.root()).kind == expected, source
		assert refs.origins.len == refs.nodes.len
		assert refs.edges.len == refs.nodes.len - 1
	}
}

fn test_type_operands_preserve_order_and_postorder_identifiers() {
	refs := type_refs('?[]&pkg.Item[int, map[string]u8]')
	expected := [
		TypeKind.named,
		.named,
		.named,
		.named,
		.map,
		.application,
		.reference,
		.array,
		.optional,
	]
	assert refs.nodes.map(it.kind) == expected
	assert refs.nodes[..4].map(it.text) == ['pkg.Item', 'int', 'string', 'u8']
	arguments := type_operands(refs, TypeId{5})
	assert arguments.map(it.typ.index) == [0, 1, 4]
	assert type_operands(refs, TypeId{4}).map(it.typ.index) == [2, 3]
	for slot, node in refs.nodes {
		for edge in refs.edges[node.start..node.end] {
			assert edge.typ.index < slot
			assert edge.role == .operand
		}
	}
}

fn test_function_parameters_and_return_edges_do_not_mix() {
	source := 'fn(mut state State, cb fn(int) !string, ...u8) ?bool'
	refs := type_refs(source)
	operands := type_operands(refs, refs.root())
	expected := [
		TypeRole.parameter_type,
		.parameter_type,
		.parameter_type,
		.return_type,
	]
	assert operands.map(it.role) == expected
	mutable := refs.get(operands[0].typ)
	assert mutable.kind == .modified
	assert mutable.text == 'mut'
	nested := type_operands(refs, operands[1].typ)
	assert nested.map(it.role) == [TypeRole.parameter_type, .return_type]
	assert refs.get(nested[0].typ).text == 'int'
	assert refs.get(nested[1].typ).kind == .fallible
	assert refs.get(operands[2].typ).kind == .variadic
	assert refs.get(operands[3].typ).kind == .optional
	unnamed := type_refs(source.replace('state ', '').replace('cb ', ''))
	assert refs.nodes == unnamed.nodes
	assert refs.edges == unnamed.edges
}

fn test_type_text_and_deferred_syntax_own_their_source() {
	cases := {
		'pkg. /* 中 */ @type':     'pkg.@type'
		'pkg /*a*/ . /*b*/ @type': 'pkg.@type'
		'& /*a*/ Item':            '&'
		'^ /*a*/ region Item':     '^region'
		'&^a Item':                '&'
		'&&Item':                  '&&'
		'^a Item':                 '^a'
		'^':                       '^'
		'shared []int':            'shared'
		'atomic int':              'atomic'
		'\$T':                     '\$T'
		'typeof(call())':          'typeof(call())'
		'struct { x int }':        'struct { x int }'
	}
	for source, expected in cases {
		refs := type_refs(source)
		assert refs.get(refs.root()).text == expected
	}
	first := type_refs('[n + 1]int')
	second := type_refs('[n + 2]int')
	assert first.nodes != second.nodes
	length := type_operands(first, first.root())[0]
	assert length.role == .length
	assert first.get(length.typ).kind == .expression
	assert first.get(length.typ).text == 'n + 1'
	inferred := type_refs('[..]int')
	inferred_length := type_operands(inferred, inferred.root())[0]
	assert inferred_length.role == .length
	assert inferred.get(inferred_length.typ).kind == .inferred_length
}

fn test_missing_type_operands_are_unknown_and_not_void() {
	cases := ['&', '[]', 'map[]int', 'Box[]', 'fn(mut)', '()']
	for source in cases {
		refs := type_refs(source)
		assert refs.nodes.any(it.kind == .unknown), source
	}
	for source in ['?', '!', 'thread', 'chan', '...', 'fn()'] {
		refs := type_refs(source)
		assert type_operands(refs, refs.root()).len == 0, source
		assert refs.nodes.all(it.kind != .unknown), source
	}
}

fn test_missing_punctuation_is_a_recovery_edge_not_a_type_argument() {
	refs := type_refs('Box[Item')
	operands := type_operands(refs, refs.root())
	expected := [TypeRole.operand, .operand, .recovery]
	assert operands.map(it.role) == expected
	assert refs.get(operands[1].typ).text == 'Item'
	assert refs.get(operands[2].typ).kind == .unknown
	assert refs.origin(operands[2].typ) == Span{8, 8}
	function := type_refs('fn(Item')
	arguments := type_operands(function, function.root())
	assert arguments.map(it.role) == [TypeRole.parameter_type, .recovery]
}

fn test_type_operand_iterators_keep_their_position_and_storage() {
	mut iterator := type_refs('map[string][]Item').operands(TypeId{3})
	first := iterator.next()?
	assert first.typ == TypeId{0}
	mut copy := iterator
	second := iterator.next()?
	assert second.typ == TypeId{2}
	assert copy.next()? == second
	assert iterator.next() == none
	assert iterator.next() == none
	assert copy.next() == none
}

fn test_type_identifiers_iterate_once_in_dependency_order() {
	refs := type_refs('map[string][]int')
	mut ids := refs.ids()
	mut copy := ids
	for index, node in refs.nodes {
		id := ids.next()?
		assert id.index == index
		assert refs.get(id) == node
	}
	assert ids.next() == none
	assert ids.next() == none
	assert copy.next()? == TypeId{0}
}

fn test_wide_function_types_keep_parameter_order_and_source_ranges() {
	count := 10000
	mut names := []string{cap: count}
	for index in 0 .. count {
		names << 'T${index}'
	}
	source := 'fn(' + names.join(', ') + ') Result'
	refs := type_refs(source)
	mut operands := refs.operands(refs.root())
	for name in names {
		operand := operands.next()?
		assert operand.role == .parameter_type
		assert refs.get(operand.typ).text == name
		span := refs.origin(operand.typ)
		assert source[span.start..span.end].trim_space() == name
	}
	returned := operands.next()?
	assert returned.role == .return_type
	assert refs.get(returned.typ).text == 'Result'
	assert operands.next() == none
}

fn test_sum_type_operands_come_from_the_declaration_view() {
	source := 'type Value = int | []string | fn() bool'
	parsed := Parse.file(Lexed.new(source))!
	declaration := parsed.tree.root().lookup(.type_declaration)?
	mut roots := Children.new[ast.TypeRef](declaration)
	refs := TypeRefs.lower(roots.next()?)
	assert refs.get(refs.root()).kind == .sum
	operands := type_operands(refs, refs.root())
	assert operands.len == 3
	assert refs.get(operands[0].typ).text == 'int'
	assert refs.get(operands[1].typ).kind == .array
	assert refs.get(operands[2].typ).kind == .function
}

fn test_deep_type_lowering_and_recovery_do_not_use_native_recursion() {
	depth := 10000
	cases := {
		'[]'.repeat(depth) + 'int':                     depth + 1
		'Box['.repeat(depth) + 'T' + ']'.repeat(depth): depth * 2 + 1
		'fn('.repeat(depth) + 'T' + ')'.repeat(depth):  depth + 1
		'map[int]'.repeat(depth) + 'T':                 depth * 2 + 1
		'Box['.repeat(depth) + 'T':                     depth * 3 + 1
	}
	for source, count in cases {
		refs := type_refs(source)
		assert refs.nodes.len == count, source[..int_min(30, source.len)]
		assert refs.edges.len == count - 1
		assert refs.origin(refs.root()) == Span{0, source.len}
	}
}

fn test_type_name_hits_exclude_qualifiers_trivia_and_punctuation() {
	source := 'map[string] /* 中😀 */ api. /* Item */ @Item[T] '
	refs := type_refs(source)
	starts := {
		'string': source.index('string')?
		'@Item':  source.index('@Item')?
		'T':      source.index('[T]')? + 1
	}
	mut expected := map[int]string{}
	for spelling, start in starts {
		for offset in start .. start + spelling.len {
			expected[offset] = spelling
		}
	}
	for offset in -1 .. source.len + 2 {
		if spelling := expected[offset] {
			hit := refs.name_at(offset)?
			span := hit.selection
			assert source[span.start..span.end] == spelling
			assert refs.get(hit.reference).kind == .named
			continue
		}
		assert refs.name_at(offset) == none
	}
	selected := refs.name_at(starts['@Item'])?
	assert refs.get(selected.reference).text == 'api.@Item'
	assert selected.selection != refs.origin(selected.reference)
}

fn test_type_name_hits_follow_token_boundaries_for_keywords_and_recovery() {
	cases := {
		'@type':      '@type'
		'pkg.type':   'type'
		'\$T':        'T'
		'\$struct':   'struct'
		'none':       'none'
		'nil':        'nil'
		'pkg.':       ''
		'pkg. /*x*/': ''
		'[]':         ''
	}
	for source, spelling in cases {
		refs := type_refs(source)
		if spelling.len == 0 {
			assert refs.names.len == 0, source
			continue
		}
		start := source.last_index(spelling)?
		hit := refs.name_at(start)?
		assert hit.selection == Span{start, start + spelling.len}
		assert refs.name_at(hit.selection.end) == none
		assert refs.names.len == 1
	}
	broken := type_refs('Box[Item')
	assert broken.name_at(0)?.reference == TypeId{0}
	assert broken.name_at(4)?.reference == TypeId{1}
	assert broken.name_at(8) == none
}

fn test_type_name_index_stays_sparse_for_deep_and_grouped_types() {
	depth := 10000
	deep := type_refs('[]'.repeat(depth) + 'Item')
	assert deep.names.len == 1
	assert deep.name_at(depth * 2)?.reference == TypeId{0}
	assert deep.name_at(depth * 2 - 1) == none
	mut names := []string{cap: depth}
	for slot in 0 .. depth {
		names << 'value${slot}'
	}
	source := 'fn f(' + names.join(', ') + ' []Item) {}'
	parsed := Parse.file(Lexed.new(source))!
	mut functions := Children.new[ast.Function](parsed.tree.root())
	refs := TypeRefs.lower(functions.next()?)
	assert refs.names.len == 1
	start := source.index('Item')?
	assert refs.name_at(start)?.selection == Span{start, start + 4}
	assert refs.name_at(source.index('value9999')?) == none
}

fn test_type_name_index_ignores_opaque_types_and_function_bodies() {
	source := 'fn f[T](x T, cb fn(int) bool) !T {' +
		' hidden := fn(value BodyType) Result {} }'
	parsed := Parse.file(Lexed.new(source))!
	mut functions := Children.new[ast.Function](parsed.tree.root())
	refs := TypeRefs.lower(functions.next()?)
	assert refs.names.len == 4
	excluded := ['f[T]', '[T]', 'x T', 'cb fn', 'fn(int)', 'BodyType', 'Result']
	for spelling in excluded {
		assert refs.name_at(source.index(spelling)?) == none, spelling
	}
	for opaque in ['typeof(value).elem', 'struct { value Item }'] {
		table := type_refs(opaque)
		assert table.names.len == 0
	}
}

fn test_name_lookup_retains_owned_ranges_after_input_scope_ends() {
	refs := type_refs('pkg. /* comment */ Item')
	start := refs.origin(refs.root()).end - 4
	hit := refs.name_at(start)?
	copy := refs
	assert copy.name_at(start)? == hit
	assert refs.name_at(-max_int) == none
	assert refs.name_at(max_int) == none
}
