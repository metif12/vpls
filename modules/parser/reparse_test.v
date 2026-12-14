module parser

import modules.task
import modules.lexer { Lexed }

fn test_outline_fallback_preserves_lookahead_before_local_declarations() {
	header := 'fn f() {\n first: for { break first }\n '
	tails := [
		'k{)}}',
		'k{]}}',
		'i{or()}(){}{}}fn',
		'e{union\ni}}',
		'sql db {{}}}fn next() {}',
		'struct { f[]{} }}fn next() {}',
		'{()}if t\n(){}else{}}fn',
		'struct Local { value int }\n',
		'union Local { value int }\n',
		'enum Local { one two }\n',
		'callback := fn () { println(1) }\n',
		'else { return }\n}\n',
		'return broken { else { value } }\n}\n',
		'if flag { fn next() {} }\n}\n',
	]
	for tail in tails {
		content := header + tail
		full := EntryPoint.file.source(content)!
		outlined := EntryPoint.declarations.source(content)!
		assert (outlined.tree).root().same_syntax((full.tree).root())
		assert outlined.lexical == full.lexical
		assert outlined.diagnostics == full.diagnostics
	}
}

fn test_parse_buffer_returns_independent_trees_and_diagnostics() {
	mut buffer := ParseBuffer{}
	content := 'fn broken( {\x01'
	first := buffer.source(content, .file)!
	expected := EntryPoint.file.source(content)!
	assert first.diagnostics.len > 0
	for source in ['fn ok() {}', 'fn x() {'.repeat(512), '', 'fn end() {}'] {
		parsed := buffer.source(source, .file)!
		cold := EntryPoint.file.source(source)!
		assert (parsed.tree).root().same_syntax((cold.tree).root())
		assert parsed.diagnostics == cold.diagnostics
		assert (first.tree).root().same_syntax((expected.tree).root())
		assert first.lexical == expected.lexical
		assert first.diagnostics == expected.diagnostics
	}
	mut token := &task.Cancellation{}
	token.cancel()
	if _ := buffer.source('fn cancelled() {}', .file, token: token) {
		assert false
	}
	last := buffer.source('fn restored() {}', .file)!
	assert last.diagnostics.len == 0
	assert (first.tree).root().same_syntax((expected.tree).root())
}

fn test_parse_workspace_bounds_exclusive_arrays_without_retaining_inputs() {
	mut buffer := ParseBuffer{}
	first := buffer.source('fn first() { one() }', .declarations)!
	contents := {
		'fn broken( {':         EntryPoint.declarations
		'fn x() {'.repeat(512): .file
		'':                     .declarations
		'fn last() {}':         .file
		'item + 1':             .expression
		'map[string]int':       .type_expression
	}
	for content, entry in contents {
		report := buffer.read[Diagnostics](content, entry)!
		parsed := buffer.source(content, entry)!
		cold := entry.source(content)!
		assert (parsed.tree).root().same_syntax((cold.tree).root())
		assert report == cold.Diagnostics
		assert parsed.Diagnostics == report
		assert buffer.capacity() > 0
	}
	buffer.budget(0)
	assert buffer.capacity() == 0
	assert first.tree.root().text() == 'fn first() { one() }'
	restored := buffer.source('fn restored() {}', .declarations)!
	assert restored.diagnostics.len == 0
}

fn test_transient_parser_preserves_inputs_and_transferred_results() {
	content := 'fn broken( {\x01'
	input := Lexed.new(content)
	kinds := input.kinds.clone()
	lexical := input.diagnostics.clone()
	borrowed := EntryPoint.file.parse(input)!
	owned := EntryPoint.file.source(content)!
	for source in ['fn ok() {}', 'fn x() {'.repeat(512), '', content] {
		EntryPoint.file.source(source)!
	}
	gc_collect()
	assert input.kinds == kinds
	assert input.diagnostics == lexical
	assert owned.lexical == lexical
	assert owned.diagnostics == borrowed.diagnostics
	assert (owned.tree).root().same_syntax((borrowed.tree).root())
	expected := EntryPoint.file.parse(input)!
	assert (borrowed.tree).root().same_syntax((expected.tree).root())
	assert borrowed.diagnostics == expected.diagnostics
}

fn test_parse_buffer_copies_only_live_diagnostics() {
	mut buffer := ParseBuffer{}
	large := buffer.source('fn broken( {\x01'.repeat(512), .file)!
	small := buffer.source('fn broken( {\x01', .file)!
	assert large.diagnostics.len > small.diagnostics.len
	assert small.diagnostics.cap == small.diagnostics.len
	assert large.diagnostics.cap == large.diagnostics.len
	gc_collect()
	expected := EntryPoint.file.source('fn broken( {\x01')!
	assert small.diagnostics == expected.diagnostics
}

fn test_reparse_matches_cold_trees_and_preserves_old_snapshots() {
	base := 'fn first(x int) int { return x + 1 }\n' +
		'fn second(y int) int { return y + 2 }\n'
	forms := [
		'\n' + base,
		'// 😀\n' + base,
		base.replace('x + 1', 'x * (1 + 2)'),
		base.replace('y + 2', 'y + 200'),
		base.replace('return x', 'z := x\nreturn z'),
		base.replace('return x + 1', 'return "\${x}".len'),
		base.replace('x + 1', 'x /* } */ + 1'),
		base.replace('x + 1', 'x +'),
		base.replace('x + 1', 'x /*'),
		base.replace('x + 1', '"unterminated'),
		base.replace('x + 1', 'x }\nfn injected() {'),
		base.replace('first', 'renamed'),
		base.replace(' int {', ' !int {'),
		base.replace('}', ''),
		'',
	]
	before := EntryPoint.file.source(base)!
	mut buffer := ParseBuffer{}
	for source in forms {
		updated := buffer.revise(before, source)!
		cold := EntryPoint.file.source(source)!
		assert (updated.tree).root().same_syntax((cold.tree).root()), source
		assert updated.lexical == cold.lexical, source
		assert updated.diagnostics == cold.diagnostics, source
		assert before.tree.source == base
		assert buffer.revise(before, base)! == before
	}
}

fn test_reparse_shifts_unrelated_diagnostics_and_nested_function_contexts() {
	mut revisions := ParseBuffer{}
	base := 'fn earlier() { \x01 }\n' +
		'$if linux {\nfn f(x int) int { return x }\n}\nfn broken( {\x01'
	before := EntryPoint.file.source(base)!
	assert before.diagnostics.len > 0
	assert before.lexical.len == 2
	forms := ['// doc\n' + base, base.replace('return x', 'return x + 123')]
	for source in forms {
		updated := revisions.revise(before, source)!
		cold := EntryPoint.file.source(source)!
		assert (updated.tree).root().same_syntax((cold.tree).root())
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
	}
}

fn test_leading_reparse_rejects_declarations_and_lexical_errors() {
	mut revisions := ParseBuffer{}
	base := 'fn first() {}\nfn second() {}\n'
	before := EntryPoint.file.source(base)!
	prefixes := ['const added = 1\n', '/* unterminated', '\x01\n']
	for prefix in prefixes {
		source := prefix + base
		updated := revisions.revise(before, source)!
		cold := EntryPoint.file.source(source)!
		assert (updated.tree).root().same_syntax((cold.tree).root())
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
	}
}

fn test_revise_preserves_the_grammar_entry_point() {
	expressions := ['a + b', 'a * (b + c)', 'call(']
	types := ['[]Item', 'map[string]&Item', 'fn (']
	assert_entry_revisions(.expression, expressions)
	assert_entry_revisions(.type_expression, types)
}

fn test_leading_edits_preserve_lexical_context_at_the_reuse_boundary() {
	mut revisions := ParseBuffer{}
	cases := {
		'#5':                         ';#5'
		' #4':                        '; #4'
		'/* inline */#-1':            '#-1'
		'#!v':                        ' #!v'
		' #!v':                       '#!v'
		'// prefix fn first() {}':    '// prefix\nfn first() {}'
		'// prefixfn first() {}':     '// prefix\nfn first() {}'
		'// prefix\xccfn first() {}': '// prefix\nfn first() {}'
		'// prefix fn firs':          '// prefix\nfn firs'
		'// prefixfn firs':           '// prefix\nfn firs'
		'// prefix\xccfn firs':       '// prefix\nfn firs'
	}
	for source, original in cases {
		before := EntryPoint.file.source(original)!
		updated := revisions.revise(before, source)!
		cold := EntryPoint.file.source(source)!
		assert (updated.tree).root().same_syntax((cold.tree).root())
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
		assert before.tree.source == original
	}
}

fn assert_entry_revisions(entry EntryPoint, sources []string) {
	mut revisions := ParseBuffer{}
	parsed := entry.parse(Lexed.new(sources[0])) or { panic(err) }
	unchanged := revisions.revise(parsed, sources[0]) or { panic(err) }
	assert unchanged == parsed
	for source in sources[1..] {
		updated := revisions.revise(parsed, source) or { panic(err) }
		cold := entry.parse(Lexed.new(source)) or { panic(err) }
		assert (updated.tree).root().same_syntax((cold.tree).root())
		assert updated.diagnostics == cold.diagnostics
	}
}

fn test_reparse_tail_validates_a_stable_declaration_before_replacement() {
	prefix := []string{len: 48, init: 'struct Item${index} {}\n'}.join('')
	base := prefix + 'fn barrier() {}\nfn first() {}\nfn last() {}\n'
	parsed := EntryPoint.file.source(base)!
	mut buffer := ParseBuffer{}
	forms := [
		base + '\nfn added() {}\n',
		base.replace('fn last() {}', 'struct Last { value int }'),
		base.replace('fn last() {}\n', ''),
		base + '\$if linux { fn added() {} }\n',
		base + 'const value = fn () int { return 1 }\n',
	]
	for source in forms {
		updated := buffer.revise(parsed, source)!
		tree := updated.tree
		cold := EntryPoint.file.source(source)!
		assert tree.root().same_syntax(cold.tree.root())
		_, shared := tree.changed_children(parsed.tree)
		assert shared >= prefix.len, source
		assert parsed.tree.source == base
	}
	broken := base + 'fn incomplete( '
	cold := EntryPoint.file.source(broken)!
	assert buffer.revise(parsed, broken)!.diagnostics == cold.diagnostics
}

fn test_body_edit_across_declarations_reuses_both_sides() {
	types := []string{len: 64, init: 'struct Item${index} {}'}.join('\n')
	body := ' println(1)\n'.repeat(1000)
	prefix := types + '\nfn work() {\n' + body + '}\n'
	header := 'fn probe() {\n'
	tail := 'fn stable() {}\nfn last() {\n' + body + '}\n'
	left := prefix + header + ' println(1)\n}\nfn barrier() {}\n' + tail
	right := prefix + header + ' println(2)\n}\nfn extra() {}\n' + tail
	for entry in [EntryPoint.file, .declarations] {
		mut buffer := ParseBuffer{}
		before := entry.source(left)!
		updated := buffer.revise(before, right)!
		mut full := ParseBuffer{}
		cold := full.source(right, entry)!
		assert buffer.capacity() < full.capacity()
		assert updated.tree.root().same_syntax(cold.tree.root())
		assert updated.diagnostics == cold.diagnostics
		_, offset := updated.tree.changed_children(before.tree)
		assert offset == prefix.len, entry.str()
		reverted := buffer.revise(updated, left)!
		assert reverted.tree.root().same_syntax(before.tree.root())
		assert before.tree.source == left
	}
}

fn test_disjoint_prefix_and_tail_edits_preserve_diagnostics_and_old_trees() {
	mut revisions := ParseBuffer{}
	base := 'module app\nfn first() {}\nfn last() {}\n'
	forms := [
		base,
		'// 😀\n' + base + '\nfn added() {}\n',
		base + '\nfn added() {}\n',
		'/* outer /* nested */ */\n' + base,
		base + 'fn incomplete( ',
		'// prefix\n' + base,
		'/* unterminated' + base,
		'// heading\n' + base,
		'// heading /* draft */\nfn edited() {}',
		'/* heading */\nfn edited() {}\nfn last() {}',
		base,
	]
	mut previous := EntryPoint.file.source(base)!
	for source in forms {
		old_text := previous.tree.source
		updated := revisions.revise(previous, source)!
		cold := EntryPoint.file.source(source)!
		assert (updated.tree).root().same_syntax((cold.tree).root())
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
		assert previous.tree.source == old_text
		previous = updated
	}
}

fn test_trailing_trivia_updates_match_cold_trees_and_recover_to_code() {
	mut revisions := ParseBuffer{}
	forms := [
		'fn f() {}\n',
		'fn f() {}\n// previous\n',
		'fn f() {}\n/* previous */\nfn g() {}\n',
		'struct Row { value int }\n',
	]
	changes := ['// next\n', '/* next */\n', 'fn added() {}\n', '/* broken']
	for content in forms {
		mut parsed := EntryPoint.declarations.source(content)!
		for suffix in changes {
			next := content + suffix
			updated := revisions.revise(parsed, next)!
			cold := EntryPoint.declarations.source(next)!
			expected := cold.tree.root()
			assert updated.tree.root().same_syntax(expected)
			assert updated.diagnostics == cold.diagnostics
			parsed = updated
		}
	}
}

fn test_cancelled_parse_and_reparse_do_not_publish_partial_trees() {
	mut revisions := ParseBuffer{}
	mut token := &task.Cancellation{}
	before := EntryPoint.file.source('fn original() {}')!
	token.cancel()
	control := task.Control{ token: token }
	input := Lexed.new('fn changed() {}', control)
	if _ := EntryPoint.file.parse(input) {
		assert false
	}
	if _ := revisions.revise(before, 'fn changed() {}', control) {
		assert false
	}
	assert before.tree.source == 'fn original() {}'
	after := revisions.revise(before, 'fn changed() {}')!
	assert after.tree.source == 'fn changed() {}'
}

fn test_trivia_edits_revalidate_the_following_declaration_boundary() {
	mut revisions := ParseBuffer{}
	prefixes := ['module app', 'import net.http as web', 'const value = 1']
	separators := ['', ' ', '/* inline */', '// joined']
	declaration := 'struct Item { value int }'
	for prefix in prefixes {
		before := EntryPoint.file.source(prefix + '\n' + declaration)!
		for separator in separators {
			source := prefix + separator + declaration
			updated := revisions.revise(before, source)!
			cold := EntryPoint.file.source(source)!
			expected := cold.tree.root()
			assert updated.tree.root().same_syntax(expected), source
			assert updated.lexical == cold.lexical, source
			assert updated.diagnostics == cold.diagnostics, source
		}
	}
}

fn test_trailing_reparse_starts_at_the_changed_lexical_boundary() {
	mut revisions := ParseBuffer{}
	base := 'fn work() {}\n' + '// retained\n'.repeat(1000)
	before := EntryPoint.file.source(base)!
	mut children := before.tree.root().children()
	function := children.node()?
	_, offset := function.trailing(base.len, base.len)?
	assert base[offset..] == '\n'
	mut forms := [base + '// appended\n']
	forms << base.trim_right('\n') + ' continued\n'
	forms << base + '/* multiline\ncomment */\n'
	forms << base + 'fn next() {}\n'
	forms << base + '/* unfinished'
	for source in forms {
		updated := revisions.revise(before, source)!
		cold := EntryPoint.file.source(source)!
		assert (updated.tree).root().same_syntax((cold.tree).root())
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
	}
	assert before.tree.source == base
}
