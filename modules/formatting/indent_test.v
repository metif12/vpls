module formatting

import modules.task { Control }
import modules.text { Snapshot }

const two_spaces = IndentStyle{2, true}

fn (style IndentStyle) check(marked string, ch string, expected ?string) ! {
	at := marked.index('|') or { return error('missing cursor') }
	content := marked.replace('|', '')
	snapshot := Snapshot.new(content)!
	line := TypedLine.at(snapshot, at, ch) or {
		assert expected == none, marked
		return
	}
	mut cursor := IndentCursor{}
	actual := cursor.edit(line, style, Control{})
	assert cursor.edit(line, style, Control{}) == actual
	edit := actual or {
		assert expected == none, marked
		return
	}
	want := expected or { return error('unexpected edit in ${marked}') }
	indent := line.indent
	assert indent.start <= edit.start && edit.end <= indent.end
	result := content[indent.start..edit.start] + edit.text
	assert result + content[edit.end..indent.end] == want, marked
}

fn test_newline_indents_the_live_scope_and_respects_editor_whitespace() {
	cases := {
		'fn f() {\n|':                              '  '
		'fn f() {|\r\n':                            '  '
		'fn f() {\r\n\tif true { // }\r\n |work()': '    '
		'fn f() {\r  print(\r |':                   '    '
		'struct Row {\n|name string\n}':            '  '
		"fn f() {\n  rows := ['}',\n|":             '    '
		'fn f() {\n  if true {\n|}\n}':             '  '
		'fn f() {\n  if true {\n|\n  }\n}':         '    '
	}
	for marked, wanted in cases { two_spaces.check(marked, '\n', wanted)! }
	tabs := IndentStyle{4, false}
	tabs.check('fn f() {\n    if true {\n|', '\n', '\t\t')!
	two_spaces.check('fn f() {\n  |value()', '\n', none)!
}

fn test_closing_delimiters_match_their_opening_lines() {
	two_spaces.check('fn f() {\n  if true {\n      }| else {', '}', '  ')!
	two_spaces.check('fn f() {\n  use(\n    [1],\n    |)', ')', '  ')!
	two_spaces.check('fn f() {\n  a := [\n    1,\n    ]|', ']', '  ')!
	two_spaces.check('fn f() {\n  /* ] */\n    }|', '}', '')!
	two_spaces.check('fn f() {\n  use(\n    ]|', ']', none)!
	two_spaces.check('fn f() {\n  do_work() }|', '}', none)!
	two_spaces.check('fn f() {\n  value|', ';', none)!
	two_spaces.check('fn f() {\n|    }', '}', none)!
}

fn test_newlines_and_braces_in_literal_text_and_comments_are_untouched() {
	for opening in ["s := 'abc", 's := r"abc', '/* outer /* nested */'] {
		prefix := 'fn f() {\n  ' + opening + '\n'
		two_spaces.check(prefix + '|', '\n', none)!
		two_spaces.check(prefix + '     }|', '}', none)!
	}
	two_spaces.check('fn f() {\n  // }|', '}', none)!
}

fn test_indent_style_expands_mixed_tab_stops_within_the_edit_budget() {
	assert two_spaces.indent(' \t ', '', .nested)? == '     '
	tabs := IndentStyle{4, false}
	assert tabs.indent(' \t ', '', .nested)? == '\t\t '
	wide := IndentStyle{max_i32, true}
	assert wide.indent('\t', '', .nested) == none
	assert wide.indent(' ', '', .aligned)? == ' '
	assert tabs.indent('     ', '\t ', .aligned) == none
	assert tabs.indent('     ', ' \t', .aligned)? == '\t '
	zero := IndentStyle{0, false}
	assert zero.indent(' \t', '', .nested)? == ' \t\t'
	assert zero.indent(' \t', '    ', .nested) == none
}

fn test_newlines_preserve_labels_continuations_and_formatting_directives() {
	two_spaces.check('struct Row {\n|pub mut: // fields\n}', '\n', none)!
	two_spaces.check('fn f() {\n  a := b +\n    |c\n}', '\n', none)!
	two_spaces.check('fn f() {\n  a := b +\n    |', '\n', none)!
	disabled := '// vfmt off\nfn f() {\n'
	two_spaces.check('fn f() {\n|// vfmt off here', '\n', none)!
	two_spaces.check('fn f() {\n|// vfmt tips', '\n', '  ')!
	two_spaces.check(disabled + '|', '\n', none)!
	two_spaces.check(disabled + '   }|', '}', none)!
	two_spaces.check(disabled + '// vfmt on\n|', '\n', '  ')!
	two_spaces.check("fn f() {\n  s := '// vfmt off'\n|", '\n', '  ')!
}

fn test_cursor_restarts_when_an_edit_changes_its_lexical_context() {
	header := 'module main\n'
	body := 'fn f() {\n  work()\n\n}\n'
	mut cursor := IndentCursor{}
	for prefix in [header, '/* unclosed\n', '// vfmt off\n', header] {
		content := prefix + body
		snapshot := Snapshot.new(content)!
		offset := content.index('\n\n')? + 1
		line := TypedLine.at(snapshot, offset, '\n')?
		mut fresh := IndentCursor{}
		cold := fresh.edit(line, two_spaces, Control{})
		assert (cold != none) == (prefix == header)
		assert cursor.edit(line, two_spaces, Control{}) == cold
	}
}

fn test_cursor_resumes_interpolation_and_recovers_after_cancellation() {
	rows := [
		'fn f() {',
		r"  value := '${[",
		'1,',
		'      ]',
		"}'",
		'next()',
		'}',
	]
	snapshot := Snapshot.new(rows.join('\n'))!
	visits := [2, 3, 4, 5, 3, 5, 2]
	mut cursor := IndentCursor{}
	for row in visits {
		offset := snapshot.offset(text.Position{row, 0}, .utf8)!
		line := TypedLine.at(snapshot, offset, '\n')?
		mut fresh := IndentCursor{}
		expected := fresh.edit(line, two_spaces, Control{})
		assert (expected != none) == (row != 4)
		assert cursor.edit(line, two_spaces, Control{}) == expected
	}
	mut cancel := &task.Cancellation{}
	cancel.cancel()
	offset := snapshot.offset(text.Position{5, 0}, .utf8)!
	line := TypedLine.at(snapshot, offset, '\n')?
	assert cursor.edit(line, two_spaces, token: cancel) == none
	assert cursor.edit(line, two_spaces, Control{})?.text == '  '
}

fn test_block_after_a_multiline_signature_uses_the_declaration_indent() {
	header := 'fn run(first int,\n  second int) ! {\n'
	two_spaces.check(header + '|', '\n', '  ')!
	two_spaces.check(header + '   }|', '}', '')!
	call := 'fn f() {\n  if valid(\n    x) {\n'
	two_spaces.check(call + '|', '\n', '    ')!
	two_spaces.check(call + '    }|\n}', '}', '  ')!
}

fn test_continued_conditions_and_enum_arms_keep_their_own_indent() {
	header := 'fn run() {\n  if first()\n    && second() {\n'
	two_spaces.check(header + '|', '\n', '    ')!
	two_spaces.check(header + '    }|\n}', '}', '  ')!
	arm := 'fn run() {\n  match value {\n    .first {\n'
	two_spaces.check(arm + '|', '\n', '      ')!
}
