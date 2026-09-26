module lexer

fn test_expected_token_descriptions() {
	expected := {
		Kind.eof:           'end of file'
		.identifier:        'identifier'
		.number:            'number'
		.left_paren:        "'('"
		.right_paren:       "')'"
		.left_bracket:      "'['"
		.right_bracket:     "']'"
		.left_brace:        "'{'"
		.right_brace:       "'}'"
		.interpolation_end: "'}'"
		.comma:             "','"
		.semicolon:         "';'"
		.colon:             "':'"
		.dollar:            "'$'"
		.pipe:              "'|'"
		.assign:            "'='"
		.declare:           "':='"
		.string_end:        'closing quote'
		.kw_fn:             "'fn'"
		.kw_in:             "'in'"
	}
	for kind, description in expected {
		assert kind.description() == description
	}
}
