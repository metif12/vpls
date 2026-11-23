module hir

import modules.testkit.semantic
import modules.parser { EntryPoint }
import modules.syntax { Kind }
import modules.vfs { FileId }

fn type_sites(source &Region) []NameSite[ItemId] {
	mut sites := []NameSite[ItemId]{}
	for fragment in source.fragments {
		for site in fragment.references.sites {
			span := site.selection
			sites << NameSite[ItemId]{fragment.owner, span}
		}
	}
	sites.sort(a.selection.start < b.selection.start)
	return sites
}

fn test_type_fragments_preserve_name_ownership_and_exact_selections() {
	text := 'type Alias = Target\n' +
		'struct Box[T] implements Reader {\n' +
		' field []Field\n callback fn(Argument) Result\n' +
		' nested struct { value Nested }\n Embedded\n}\n' +
		'interface Service { call(value Input) Reply }\n' +
		'enum Code as u16 { one }\n__global state Global\n' +
		'fn C.foreign(value Foreign) ForeignResult\n' +
		'fn run(value Parameter) !Output { hidden := fn(x Body) {} }'
	parsed := EntryPoint.file.source(text)!
	assert parsed.diagnostics.len == 0
	mut registry := Registry{ file: FileId(1) }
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
	sites := type_sites(source)
	assert sites.len == owners.len
	for site in sites {
		span := site.selection
		name := text[span.start..span.end]
		assert source.index.item(site.id)?.names == [owners[name]]
	}
}

fn test_nested_anonymous_types_skip_initializers_and_opaque_expressions() {
	text := 'fn f(x struct { value Inner }, y Outer) Return {}\n' +
		'struct S { field Declared = Value{} }\n' +
		'const hidden = fn(value Closure) Result {}\n' +
		'type Query = typeof(fn(value Opaque) Result {})'
	parsed := EntryPoint.file.source(text)!
	mut registry := Registry{ file: FileId(2) }
	source := registry.source(parsed.tree)!
	expected := ['Inner', 'Outer', 'Return', 'Declared']
	sites := type_sites(source)
	assert sites.len == expected.len
	for slot, site in sites {
		span := site.selection
		assert text[span.start..span.end] == expected[slot]
		owner := source.index.item(site.id)?
		field := expected[slot] in ['Inner', 'Declared']
		kind := match field {
			true { Kind.field_declaration }
			false { .function_declaration }
		}
		assert owner.kind == kind
	}
}

fn test_type_fragments_keep_recovered_names_and_conditional_owners() {
	text := '\$if linux { type Alias = api. /* 中😀 */ @Item }\n' +
		'fn unfinished(value Box[Known'
	parsed := EntryPoint.file.source(text)!
	assert parsed.diagnostics.len > 0
	mut registry := Registry{ file: FileId(3) }
	source := registry.source(parsed.tree)!
	sites := type_sites(source)
	expected := ['@Item', 'Box', 'Known']
	assert sites.len == expected.len
	for slot, site in sites {
		span := site.selection
		assert text[span.start..span.end] == expected[slot]
		assert source.index.origin(site.id)?.range.contains(span)
	}
}

fn test_type_reference_storage_tracks_names_not_structural_depth() {
	depth := 10000
	text := 'fn f(' + 'arg, '.repeat(depth - 1) + 'last ' +
		'[]'.repeat(depth) + 'Item) {}'
	parsed := EntryPoint.file.source(text)!
	mut registry := Registry{ file: FileId(4) }
	source := registry.source(parsed.tree)!
	assert source.fragments.len == 1
	fragment := source.fragments[0]
	assert fragment.owner == source.index.id(0)
	assert fragment.references.sites.map(it.id) == ['Item']
	assert fragment.references.sites.len == 1
}

fn test_type_fragments_require_a_complete_name() {
	for text in ['', 'type Alias = api.', 'fn f() {}', 'import lib'] {
		parsed := EntryPoint.file.source(text)!
		mut registry := Registry{ file: FileId(1) }
		source := registry.source(parsed.tree)!
		assert source.fragments.len == 0
	}
}

fn test_foreign_constants_do_not_collect_initializer_types() {
	text := 'const C.first Item\nconst C.second []api.Other\n' +
		'const instance = Ignored{}\n' +
		'const callback = fn(value Hidden) Body {}'
	parsed := EntryPoint.file.source(text)!
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	sites := type_sites(source)
	assert sites.len == 2
	expected := ['C.first', 'C.second']
	for slot, site in sites {
		item := source.index.item(site.id)?
		assert item.kind == .const_declaration
		assert item.names == [expected[slot]]
	}
}

fn test_signature_defaults_precede_function_regions_without_overlapping() {
	content := 'fn f[T](value struct {\n' +
		'cb fn(T) T = fn (p T) T { return p }\n' +
		'}) { use(value) }'
	parsed := EntryPoint.file.source(content)!
	assert parsed.diagnostics.len == 0
	mut registry := Registry{ file: FileId(1) }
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
	parsed := EntryPoint.file.source(content)!
	assert parsed.diagnostics.len == 0
	mut registry := Registry{ file: FileId(1) }
	source := registry.source(parsed.tree)!
	assert source.bodies.len == 2
	expected := ['value', 'factory']
	for slot, body in source.bodies {
		item := source.index.item(body.owner)?
		assert item.names == [expected[slot]]
	}
	first := semantic.reference_sites(source.bodies[0]).map(it.selection.start)
	second := semantic.reference_sites(source.bodies[1]).map(it.selection.start)
	for point in first {
		assert point !in second
	}
}
