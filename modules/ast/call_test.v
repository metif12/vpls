module ast

import modules.lexer { Lexed }
import modules.parser { Parse }

fn test_call_cursor_tracks_only_direct_argument_separators() {
	cases := {
		'outer(|)':                   'outer:0'
		'outer(1|, 2)':               'outer:0'
		'outer(1,| 2)':               'outer:1'
		'outer(inner(1,| 2), 3)':     'inner:1'
		'outer(inner(1, 2)|, 3)':     'outer:0'
		'outer([1, 2], /* , */| 3)':  'outer:1'
		'outer("a,b", {"x": 2},| 3)': 'outer:2'
		'outer(a: 1, b:| 2)':         'outer:0'
		'outer(1, a: 2, b:| 3)':      'outer:1'
		'outer(1\na: 2\nb:| 3)':      'outer:1'
		'api.outer[int](1,| 2)':      'outer:1'
		'(outer)(|)':                 'outer:0'
		'outer(fn () { inner(|) })':  'inner:0'
		'outer(fn () {}|, 2)':        'outer:0'
		'outer(fn () { | })':         ''
		'outer|()':                   ''
		'outer()|':                   ''
		'outer()[|0]':                ''
		'outer(unknown(|))':          'unknown:0'
		'outer(1,|':                  'outer:1'
	}
	for marked, expected in cases {
		offset := marked.index('|')?
		content := marked.replace('|', '')
		parsed := Parse.expression(Lexed.new(content))!
		call := Call.at(parsed.tree, offset) or {
			assert expected == '', marked
			continue
		}
		name := call.name()?.text()
		assert '${name}:${call.argument}' == expected, marked
	}
}

fn test_call_cursor_is_iterative_and_keeps_unknown_callees_distinct() {
	content := 'f('.repeat(10000) + '0' + ')'.repeat(10000)
	parsed := Parse.expression(Lexed.new(content))!
	call := Call.at(parsed.tree, 20000)?
	assert call.name()?.text() == 'f'
	assert call.argument == 0
	assert Call.at(parsed.tree, -1) == none
	assert Call.at(parsed.tree, content.len + 1) == none
	for source in ['make()(', 'callbacks[0](', 'fn () {}('] {
		file := Parse.expression(Lexed.new(source))!
		found := Call.at(file.tree, source.len)?
		assert found.name() == none || source.starts_with('callbacks')
	}
}
