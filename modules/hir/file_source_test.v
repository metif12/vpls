module hir

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.vfs { FileId }

fn test_file_source_selects_declaration_fragments_at_exact_name_bytes() {
	text := 'type Alias = Target\n' +
		'struct Box[T] implements Reader {\n' +
		' field []Field\n callback fn(Argument) Result\n' +
		' nested struct { value Nested }\n Embedded\n}\n' +
		'interface Service { call(value Input) Reply }\n' +
		'enum Code as u16 { one }\n__global state Global\n' +
		'fn C.foreign(value Foreign) ForeignResult\n' +
		'fn run(value Parameter) !Output { hidden := fn(x Body) {} }'
	parsed := Parse.file(Lexed.new(text))!
	assert parsed.diagnostics.len == 0
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree)!
	owners := {
		'Target':        'Alias'
		'Reader':        'Box'
		'Field':         'field'
		'Argument':      'callback'
		'Result':        'callback'
		'Nested':        'value'
		'Embedded':      'Embedded'
		'Input':         'call'
		'Reply':         'call'
		'u16':           'Code'
		'Global':        'state'
		'Foreign':       'C.foreign'
		'ForeignResult': 'C.foreign'
		'Parameter':     'run'
		'Output':        'run'
	}
	mut expected := map[int]string{}
	for name, owner in owners {
		start := text.index(name)?
		for offset in start .. start + name.len {
			expected[offset] = owner
		}
	}
	for offset in -1 .. text.len + 1 {
		owner := expected[offset] or {
			assert source.at(offset) == none, '${offset}'
			continue
		}
		fragment := source.at(offset)?
		item := source.index.item(fragment.owner)?
		actual := if item.names.len > 0 { item.names[0] } else { '' }
		assert actual == owner, '${offset}: ${actual} != ${owner}'
		assert fragment.references.name_at(offset) != none
	}
	assert source.locations.len == owners.len
	assert source.at(min_int) == none
	assert source.at(max_int) == none
}

fn test_file_source_orders_nested_anonymous_members_and_skips_expressions() {
	text := 'fn f(x struct { value Inner }, y Outer) Return {}\n' +
		'struct S { field Declared = Value{} }\n' +
		'const hidden = fn(value Closure) Result {}\n' +
		'type Query = typeof(fn(value Opaque) Result {})'
	parsed := Parse.file(Lexed.new(text))!
	assert parsed.diagnostics.len == 0
	mut registry := Registry.new(FileId(2))
	source := registry.source(parsed.tree)!
	expected := ['Inner', 'Outer', 'Return', 'Declared']
	assert source.locations.len == expected.len
	for slot, name in expected {
		span := source.locations[slot].selection
		assert text[span.start..span.end] == name
		fragment := source.at(span.start)?
		owner := source.index.item(fragment.owner)?
		kind := if name in ['Inner', 'Declared'] {
			Kind.field_declaration
		} else {
			Kind.function_declaration
		}
		assert owner.kind == kind
	}
	for name in ['Value', 'Closure', 'Opaque', 'Result'] {
		assert source.at(text.index(name)?) == none
	}
}

fn test_file_source_keeps_recovered_names_and_conditional_owners() {
	text := '\$if linux { type Alias = api. /* 中😀 */ @Item }\n' +
		'fn unfinished(value Box[Known'
	parsed := Parse.file(Lexed.new(text))!
	assert parsed.diagnostics.len > 0
	mut registry := Registry.new(FileId(3))
	source := registry.source(parsed.tree)!
	expected := ['@Item', 'Box', 'Known']
	assert source.locations.len == expected.len
	for name in expected {
		offset := text.index(name)?
		fragment := source.at(offset)?
		assert fragment.references.name_at(offset)?.selection.start == offset
		assert source.index.origin(fragment.owner) != none
	}
	assert source.at(text.index('api')?) == none
	assert source.at(text.index('中')?) == none
	assert source.at(text.len) == none
}

fn test_file_source_storage_tracks_names_instead_of_structural_depth() {
	depth := 10000
	text := 'fn f(' + 'arg, '.repeat(depth - 1) + 'last ' +
		'[]'.repeat(depth) + 'Item) {}'
	parsed := Parse.file(Lexed.new(text))!
	mut registry := Registry.new(FileId(4))
	source := registry.source(parsed.tree)!
	assert source.fragments.len == 1
	assert source.locations.len == 1
	fragment := source.at(text.index('Item')?)?
	assert fragment.owner == source.index.ids[0]
	assert fragment.references.nodes.len == depth + 2
}

fn test_file_source_requires_a_complete_name_in_a_declaration_type() {
	for text in ['', 'type Alias = api.', 'fn f() {}', 'import lib'] {
		parsed := Parse.file(Lexed.new(text))!
		mut registry := Registry.new(FileId(1))
		source := registry.source(parsed.tree)!
		assert source.fragments.len == 0
		assert source.locations.len == 0
		assert source.at(0) == none
		assert source.at(text.len) == none
	}
}

fn test_file_source_collects_foreign_constant_types_without_initializers() {
	text := 'const C.first Item\nconst C.second []api.Other\n' +
		'const instance = Ignored{}\n' +
		'const callback = fn(value Hidden) Body {}'
	parsed := Parse.file(Lexed.new(text))!
	assert parsed.diagnostics.len == 0
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree)!
	owners := {
		'Item':  'C.first'
		'Other': 'C.second'
	}
	assert source.locations.len == owners.len
	for name, owner in owners {
		fragment := source.at(text.index(name)?)?
		item := source.index.item(fragment.owner)?
		assert item.kind == .const_declaration
		assert item.names == [owner]
	}
	for name in ['api', 'Ignored', 'Hidden', 'Body'] {
		assert source.at(text.index(name)?) == none
	}
}

fn test_signature_defaults_precede_function_regions_without_overlapping() {
	content := 'fn f[T](value struct {\n' +
		'cb fn(T) T = fn (p T) T { return p }\n' +
		'}) { use(value) }'
	parsed := Parse.file(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree)!
	assert source.bodies.len == 2
	function := source.bodies[0]
	initializer := source.bodies[1]
	assert initializer.range.end <= function.range.start
	assert source.index.item(initializer.owner)?.names == ['cb']
	assert source.index.item(function.owner)?.names == ['f']
	assert function.range.start == content.index('{ use(value)')?
	assert initializer.range.start == content.index('fn (p T)')?
}

fn test_nested_type_defaults_preserve_pending_outer_initializer_coverage() {
	content := 'struct Item {}\nstruct Box { value struct {\n' +
		'factory fn() Item = fn () Item { return Item{} }\n' +
		'} = struct { next Item = Item{} }{} }'
	parsed := Parse.file(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	mut registry := Registry.new(FileId(1))
	source := registry.source(parsed.tree)!
	assert source.bodies.len == 2
	expected := ['value', 'factory']
	for slot, body in source.bodies {
		item := source.index.item(body.owner)?
		assert item.names == [expected[slot]]
	}
	first := source.bodies[0].references.map(it.selection.start)
	second := source.bodies[1].references.map(it.selection.start)
	for point in first {
		assert point !in second
	}
}

fn test_source_regions_cannot_relocate_between_file_identities() {
	parsed := Parse.file(Lexed.new('struct Item {}'))!
	mut first := Registry.new(FileId(1))
	mut second := Registry.new(FileId(2))
	left := first.source(parsed.tree)!
	right := second.source(parsed.tree)!
	assert left.relocated(right.index, 0) == none
	assert right.displacement(left) == none
	node := parsed.tree.root().lookup(.struct_declaration)?
	region := left.index.source(node)!
	assert region.relocated(right.index, 0) == none
	assert region.region()? == Span{node.start, node.end}
}
