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

fn test_member_access_refines_the_receiver_and_complete_field_token() {
	forms := {
		'call().field':         true
		'(Row{}).field':        true
		'input /*中*/ . @type': true
		'input.':               false
		'.field':               false
	}
	for content, expected in forms {
		parsed := EntryPoint.expression.source(content)!
		mut nodes := parsed.tree.root().children()
		node := nodes.node()?
		member := MemberAccess.cast(node) or {
			assert !expected, content
			continue
		}
		assert expected, content
		assert member.receiver.end <= member.name.start
	}
}
