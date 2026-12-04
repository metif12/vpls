module lexer

fn test_leading_trivia_uses_lexical_boundaries() {
	expected := {
		'fn first() {}':                    'fn first() {}'
		' \t\r\nmodule app':                'module app'
		'// 😀\nmodule app':                'module app'
		'/* outer /* inner */ */fn f() {}': 'fn f() {}'
		'/* closed */ // last\n@[heap]':    '@[heap]'
		'"// literal"':                     '"// literal"'
		'// unfinished':                    ''
		'/* unfinished':                    ''
		'':                                 ''
	}
	for source, tail in expected {
		assert Lexed.leading(source, Kind.is_trivia)! == source.len - tail.len
	}
}
