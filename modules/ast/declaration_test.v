module ast

import modules.lexer { Lexed }
import modules.parser { Parse }

fn test_declaration_views_classify_without_entering_bodies() {
	source := 'struct Item { value int }\n' +
		'union Number { value int }\nenum Mode { on }\n' +
		'interface Reader { read() int }\ntype Alias = Item\n' +
		'const limit = 3\nfn plain() { type Hidden = int }\n' +
		'fn (r Item) run() {}\nfn C.puts(&char) int\n' +
		'fn (r Item) + (x Item) Item { return r }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut declarations := Children.new[Declaration](parsed.tree.root())
	mut names := []string{}
	mut kinds := []DeclarationKind{}
	for declaration in declarations {
		mut declared := declaration.names()
		names << declared.next()?.text()
		assert declared.next() == none
		kinds << declaration.kind
		assert voidptr(declaration.syntax.tree) == voidptr(parsed.tree)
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
	assert Declaration.cast(parsed.tree.root()) == none
}

fn test_name_view_preserves_selection_and_normalizes_internal_trivia() {
	source := 'fn C. /*中*/ puts()\nstruct {}\nfn C.'
	parsed := Parse.file(Lexed.new(source))!
	mut declarations := Children.new[Declaration](parsed.tree.root())
	first := declarations.next()?
	mut names := first.names()
	name := names.next()?
	assert name.text() == 'C.puts'
	assert source[name.start..name.end] == 'C. /*中*/ puts'
	assert name.syntax.text() == 'C. /*中*/ puts'
	second := declarations.next()?
	mut missing := second.names()
	assert missing.next() == none
	third := declarations.next()?
	mut incomplete := third.names()
	assert incomplete.next()?.text() == 'C.'
	assert Name.cast(parsed.tree.root()) == none
}

fn test_member_names_keep_grouping_and_direct_children() {
	source := 'struct Data { a, b int\n nested struct { hidden int } }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut declarations := Children.new[Declaration](parsed.tree.root())
	outer := declarations.next()?
	members := outer.syntax.lookup(.member_list)?
	mut fields := Children.new[Declaration](members)
	group := fields.next()?
	mut names := group.names()
	assert names.next()?.text() == 'a'
	assert names.next()?.text() == 'b'
	assert names.next() == none
	assert fields.next()?.kind == .field
	assert fields.next() == none
}
