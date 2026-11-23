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
		assert Lexed.leading(source) == source.len - tail.len
	}
}

fn test_module_prefix_preserves_following_declarations_and_recovery() {
	cases := {
		'module widgets\nfn widgets_main() {}':   '\nfn widgets_main() {}'
		'// header\nmodule @type; struct Box {}': '; struct Box {}'
		'module\nfn trailer() {}':                'module\nfn trailer() {}'
		'// field\nfn value() {}':                '// field\nfn value() {}'
		'/* unfinished':                          '/* unfinished'
	}
	for source, body in cases {
		assert source[Lexed.after_module(source)..] == body
	}
}

fn test_selector_scan_observes_tokens_and_interpolations() {
	method := 'find'
	interpolation := "'\u0024{x.find()}'"
	line_comment := 'x.// gap\n find'
	present := ['x.find()', 'x. /* gap */ find', line_comment, interpolation]
	absent := ['fn find() {}', '// x.find()', "r'x.find()'", 'x.find_more()']
	for source in present {
		assert Lexed.selects(source, method)!
	}
	for source in absent {
		assert !Lexed.selects(source, method)!
	}
	assert Lexed.selects('x.@match()', 'match')!
}
