module ast

import modules.lexer { Lexed }
import modules.parser { Parse }

fn test_name_paths_preserve_segments_and_ignore_trivia() {
	parsed := Parse.expression(Lexed.new('api /* 中 */ . Color . @type'))!
	mut nodes := parsed.tree.root().children()
	path := NamePath.cast(nodes.node()?)?
	assert path.root.text() == 'api'
	mut tail := path.tail
	mut parts := []string{}
	for {
		token := tail.token() or { break }
		parts << token.text()
	}
	assert parts == ['.', 'Color', '.', '@type']
}

fn test_name_paths_reject_expressions_and_incomplete_members() {
	cases := ['call().field', '(value).field', 'xs[0].field', 'value.', '.red']
	for content in cases {
		parsed := Parse.expression(Lexed.new(content))!
		mut nodes := parsed.tree.root().children()
		assert NamePath.cast(nodes.node()?) == none, content
	}
}

fn test_field_labels_require_a_named_initializer() {
	content := 'Item{value: 1, @type: 2, nested: Inner{value: 3}}'
	parsed := Parse.expression(Lexed.new(content))!
	mut labels := []string{}
	for node in parsed.tree.walk() {
		label := FieldLabel.cast(node) or { continue }
		labels << label.token.text()
	}
	assert labels == ['value', '@type', 'nested', 'value']
}

fn test_parameter_nominal_heads_preserve_pointer_and_container_boundaries() {
	forms := {
		'Record':         true
		'&api.Record[T]': true
		'&&Record':       true
		'?Record':        false
		'!Record':        false
		'[]Record':       false
		'[3]Record':      false
		'map[int]Record': false
		'chan Record':    false
		'fn () Record':   false
	}
	for content, expected in forms {
		parsed := Parse.type_expression(Lexed.new(content))!
		mut nodes := parsed.tree.root().children()
		typ := TypeRef.cast(nodes.node()?)?
		assert (typ.nominal() != none) == expected, content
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
		parsed := Parse.expression(Lexed.new(content))!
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
