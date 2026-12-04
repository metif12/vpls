module ast

import modules.parser { EntryPoint }

fn test_declaration_views_classify_without_entering_bodies() {
	source := 'struct Item { value int }\n' +
		'union Number { value int }\nenum Mode { on }\n' +
		'interface Reader { read() int }\ntype Alias = Item\n' +
		'const limit = 3\nfn plain() { type Hidden = int }\n' +
		'fn (r Item) run() {}\nfn C.puts(&char) int\n' +
		'fn (r Item) + (x Item) Item { return r }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	mut declarations := parsed.tree.root().children()
	mut names := []string{}
	mut kinds := []DeclarationKind{}
	for declaration in declarations {
		kind := DeclarationKind.of(declaration) or { continue }
		mut declared := Children.new[Name](declaration)
		names << declared.next()?.text()
		assert declared.next() == none
		kinds << kind
		assert voidptr(declaration.tree) == voidptr(parsed.tree)
	}
	expected_names := [
		'Item',
		'Number',
		'Mode',
		'Reader',
		'Alias',
		'limit',
		'plain',
		'run',
		'C.puts',
		'+',
	]
	expected_kinds := [
		DeclarationKind.structure,
		.union_type,
		.enumeration,
		.interface_type,
		.type_alias,
		.constant,
		.function,
		.method,
		.function,
		.method,
	]
	assert names == expected_names
	assert kinds == expected_kinds
	assert DeclarationKind.of(parsed.tree.root()) == none
}

fn test_name_view_preserves_selection_and_normalizes_internal_trivia() {
	source := 'fn C. /*中*/ puts()\nstruct {}\nfn C.'
	parsed := EntryPoint.file.source(source)!
	mut declarations := parsed.tree.root().children()
	first := declarations.node()?
	mut names := Children.new[Name](first)
	name := names.next()?
	assert name.text() == 'C.puts'
	assert source[name.start..name.last.end] == 'C. /*中*/ puts'
	assert name.syntax.text() == 'C. /*中*/ puts'
	second := declarations.node()?
	mut missing := Children.new[Name](second)
	assert missing.next() == none
	third := declarations.node()?
	mut incomplete := Children.new[Name](third)
	assert incomplete.next()?.text() == 'C.'
	assert Name.cast(parsed.tree.root()) == none
}

fn test_member_names_keep_grouping_and_direct_children() {
	source := 'struct Data { a, b int\n nested struct { hidden int } }'
	parsed := EntryPoint.file.source(source)!
	assert parsed.diagnostics.len == 0
	mut declarations := parsed.tree.root().children()
	outer := declarations.node()?
	members := outer.lookup(.member_list)?
	mut fields := members.children()
	group := fields.node()?
	mut names := Children.new[Name](group)
	assert names.next()?.text() == 'a'
	assert names.next()?.text() == 'b'
	assert names.next() == none
	assert DeclarationKind.of(fields.node()?)? == .field
	assert fields.node() == none
}
