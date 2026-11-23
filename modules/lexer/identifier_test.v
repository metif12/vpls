module lexer

fn test_identifier_validation_rejects_injection_and_reserved_expansions() {
	valid := {
		'value':   'value'
		'_value2': '_value2'
		'@type':   'type'
	}
	for input, expected in valid {
		name := Identifier.new(input)!
		assert name.text == input
		assert name.name == expected
	}
	invalid := [
		'',
		'_',
		'__hidden',
		'@FN',
		'@value',
		'@',
		'@@type',
		'type',
		'123abc',
		'中',
		'a b',
		'a.b',
		'a\n',
		'a\x00b',
		'a/*b*/',
	]
	for input in invalid {
		if _ := Identifier.new(input) {
			assert false, input
		}
	}
}

fn test_unescape_removes_one_prefix() {
	assert Identifier.unescape('@match') == 'match'
	assert Identifier.unescape('@U') == 'U'
	assert Identifier.unescape('@@value') == '@value'
}
