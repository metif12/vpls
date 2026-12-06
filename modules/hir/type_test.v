module hir

import modules.ast { Children }
import modules.parser { EntryPoint }

fn type_refs(source string) HeaderRefs {
	parsed := EntryPoint.type_expression.source(source) or { panic(err) }
	mut roots := Children.new[ast.TypeRef](parsed.tree.root())
	root := roots.next() or { panic('no type root: ${source}') }
	return HeaderRefs.lower(root)
}

fn test_type_references_keep_names_and_skip_shape_only_syntax() {
	integer := ['int']
	pair := ['int', 'string']
	empty := []string{}
	cases := {
		'int':                integer
		'pkg.Type':           ['pkg.Type']
		'Box[int]':           ['Box', 'int']
		'&int':               integer
		'&&int':              integer
		'?int':               integer
		'!int':               integer
		'shared []int':       integer
		'...int':             integer
		'^a int':             integer
		'[]int':              integer
		'[n + 1]int':         integer
		'map[string]int':     ['string', 'int']
		'chan int':           integer
		'thread int':         integer
		'(int, string)':      pair
		'fn(int) string':     pair
		'typeof(value).elem': empty
		'struct { x int }':   empty
		'union { x int }':    empty
	}
	for source, expected in cases {
		refs := type_refs(source)
		assert refs.sites.map(it.id) == expected, source
		assert refs.sites.len == expected.len
	}
}

fn test_nested_type_names_are_ordered_and_ignore_parameter_labels() {
	refs := type_refs('?[]&pkg.Item[int, map[string]u8]')
	assert refs.sites.map(it.id) == ['pkg.Item', 'int', 'string', 'u8']
	source := 'fn(mut state State, cb fn(int) !string, ...u8) ?bool'
	named := type_refs(source)
	assert named.sites.map(it.id) == ['State', 'int', 'string', 'u8', 'bool']
	unlabeled := type_refs(source.replace('state ', '').replace('cb ', ''))
	assert named.sites.map(it.id) == unlabeled.sites.map(it.id)
	assert named.sites.map(it.selection) != unlabeled.sites.map(it.selection)
}

fn test_type_spellings_are_normalized_without_retaining_other_syntax() {
	cases := {
		'pkg. /* 中 */ @type':     'pkg.@type'
		'pkg /*a*/ . /*b*/ @type': 'pkg.@type'
		'& /*a*/ Item':            'Item'
		'^ /*a*/ region Item':     'Item'
		'&^a Item':                'Item'
		'&&Item':                  'Item'
		'shared []int':            'int'
		'atomic int':              'int'
		'\$T':                     '\$T'
	}
	for source, expected in cases {
		assert type_refs(source).sites.map(it.id) == [expected], source
	}
	first := type_refs('[n + 1]int').sites.map(it.id)
	assert first == type_refs('[n + 2]int').sites.map(it.id)
	assert type_refs('[..]int').sites.map(it.id) == ['int']
}

fn test_recovery_does_not_invent_names() {
	incomplete := [
		'&',
		'[]',
		'fn(mut)',
		'()',
		'?',
		'!',
		'thread',
		'chan',
		'...',
	]
	for source in incomplete {
		assert type_refs(source).sites.len == 0, source
	}
	assert type_refs('map[]int').sites.map(it.id) == ['int']
	assert type_refs('Box[]').sites.map(it.id) == ['Box']
	assert type_refs('Box[Item').sites.map(it.id) == ['Box', 'Item']
	assert type_refs('fn(Item').sites.map(it.id) == ['Item']
}

fn test_wide_function_types_keep_name_order_and_selections() {
	mut names := []string{cap: 10001}
	for index in 0 .. 10000 {
		names << 'T${index}'
	}
	source := 'fn(' + names.join(', ') + ') Result'
	names << 'Result'
	refs := type_refs(source)
	assert refs.sites.map(it.id) == names
	for slot, site in refs.sites {
		span := site.selection
		assert source[span.start..span.end] == names[slot]
	}
}

fn test_sum_type_references_come_from_the_declaration_view() {
	source := 'type Value = int | []string | fn() bool'
	parsed := EntryPoint.file.source(source)!
	declaration := parsed.tree.root().lookup(.type_declaration)?
	mut roots := Children.new[ast.TypeRef](declaration)
	refs := HeaderRefs.lower(roots.next()?)
	assert refs.sites.map(it.id) == ['int', 'string', 'bool']
}

fn test_deep_type_lowering_and_recovery_do_not_use_native_recursion() {
	depth := 10000
	cases := {
		'[]'.repeat(depth) + 'int':                     1
		'Box['.repeat(depth) + 'T' + ']'.repeat(depth): depth + 1
		'fn('.repeat(depth) + 'T' + ')'.repeat(depth):  1
		'map[int]'.repeat(depth) + 'T':                 depth + 1
		'Box['.repeat(depth) + 'T':                     depth + 1
	}
	for source, count in cases {
		refs := type_refs(source)
		assert refs.sites.len == count
	}
}

fn test_type_name_sites_exclude_qualifiers_trivia_and_punctuation() {
	source := 'map[string] /* 中😀 */ api. /* Item */ @Item[T] '
	refs := type_refs(source)
	assert refs.sites.map(it.id) == ['string', 'api.@Item', 'T']
	expected := ['string', '@Item', 'T']
	for slot, site in refs.sites {
		span := site.selection
		assert source[span.start..span.end] == expected[slot]
	}
	for invalid in ['pkg.', 'pkg. /*x*/', '[]'] {
		assert type_refs(invalid).sites.len == 0
	}
	for spelling in ['@type', 'pkg.type', '\$T', '\$struct', 'none', 'nil'] {
		named := type_refs(spelling)
		assert named.sites.len == 1
		span := named.sites[0].selection
		assert named.sites[0].id.ends_with(spelling[span.start..span.end])
	}
}

fn test_type_name_index_stays_sparse_for_deep_and_grouped_types() {
	depth := 10000
	deep := type_refs('[]'.repeat(depth) + 'Item')
	assert deep.sites.len == 1
	assert deep.sites.map(it.selection) == [Span{depth * 2, depth * 2 + 4}]
	mut names := []string{cap: depth}
	for slot in 0 .. depth {
		names << 'value${slot}'
	}
	source := 'fn f(' + names.join(', ') + ' []Item) {}'
	parsed := EntryPoint.file.source(source)!
	mut functions := Children.new[ast.Function](parsed.tree.root())
	refs := HeaderRefs.lower(functions.next()?)
	assert refs.sites.len == 1
	start := source.index('Item')?
	assert refs.sites.map(it.selection) == [Span{start, start + 4}]
}

fn test_type_name_index_ignores_opaque_types_and_function_bodies() {
	source := 'fn f[T](x T, cb fn(int) bool) !T {' +
		' hidden := fn(value BodyType) Result {} }'
	parsed := EntryPoint.file.source(source)!
	mut functions := Children.new[ast.Function](parsed.tree.root())
	refs := HeaderRefs.lower(functions.next()?)
	assert refs.sites.len == 4
	excluded := ['f[T]', '[T]', 'x T', 'cb fn', 'fn(int)', 'BodyType', 'Result']
	for spelling in excluded {
		start := source.index(spelling)?
		assert refs.sites.all(it.selection.start != start), spelling
	}
	for opaque in ['typeof(value).elem', 'struct { value Item }'] {
		table := type_refs(opaque)
		assert table.sites.len == 0
	}
}

fn test_names_and_positions_survive_the_input_scope() {
	refs := type_refs('pkg. /* comment */ Item')
	assert refs.sites.map(it.id) == ['pkg.Item']
	assert refs.sites.map(it.selection) == [Span{19, 23}]
	gc_collect()
	assert refs.sites[0].id == 'pkg.Item'
}
