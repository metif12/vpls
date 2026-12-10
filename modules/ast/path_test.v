module ast

import modules.parser { EntryPoint }

fn test_name_paths_preserve_segments_and_ignore_trivia() {
	parsed := EntryPoint.expression.source('api /* 中 */ . Color . @type')!
	mut nodes := parsed.tree.root().children()
	path := NamePath.cast(nodes.node()?)?
	assert path.root.text() == 'api'
	assert path.members.map(it.text()) == ['Color', '@type']
}

fn test_name_paths_reject_expressions_and_incomplete_members() {
	cases := ['call().field', '(value).field', 'xs[0].field', 'value.', '.red']
	for content in cases {
		parsed := EntryPoint.expression.source(content)!
		mut nodes := parsed.tree.root().children()
		assert NamePath.cast(nodes.node()?) == none, content
	}
}

fn test_selectors_distinguish_receivers_and_completion_sites() {
	forms := {
		'call().field':         'field'
		'(Row{}).field':        'field'
		'input /*中*/ . @type': '@type'
		'input.':               '.'
		'.field':               'field'
	}
	for content, expected in forms {
		parsed := EntryPoint.expression.source(content)!
		mut nodes := parsed.tree.root().children()
		member := Selector.cast(nodes.node()?)?
		assert (member.receiver == none) == content.starts_with('.')
		assert (member.name() == none) == content.ends_with('.')
		assert member.site.text() == expected
	}
}

fn test_import_paths_validate_identifiers_and_preserve_original_ranges() {
	spelling := 'pkg /* @ */ . tools'
	source := 'import ' + spelling + ' as kit\nimport pkg.@type'
	tree := EntryPoint.declarations.source(source)!.tree
	mut imports := Imports.from(tree.root())
	path := imports.next()?
	assert path.borrowed_text() == 'pkg.tools'
	assert source[path.start..path.last.end] == spelling
	assert path.text() == ImportPath.at(tree, path.start)?.text()
	assert imports.next() == none
}
