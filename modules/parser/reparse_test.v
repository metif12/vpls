module parser

import modules.lexer { Lexed }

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
		base.replace('x + 1', 'x }\nfn injected() {'),
		base.replace('first', 'renamed'),
		base.replace(' int {', ' !int {'),
		base.replace('}', ''),
		'',
	]
	before := Parse.file(Lexed.new(base))!
	for source in forms {
		updated := before.revise(source)!
		cold := Parse.file(Lexed.new(source))!
		assert *updated.tree == *cold.tree, source
		assert updated.lexical == cold.lexical, source
		assert updated.diagnostics == cold.diagnostics, source
		assert before.tree.source == base
		assert before.revise(base)! == before
	}
}

fn test_reparse_uses_complete_function_and_leading_trivia_boundaries() {
	base := 'fn first() int { return 1 }\nfn second() {}'
	before := Parse.file(Lexed.new(base))!
	forms := [
		'\n' + base,
		'// 中😀\n' + base,
		base.replace('return 1', 'return 1000'),
	]
	for source in forms {
		change := Change.between(base, source)
		tree := before.reparse(source, change)?
		cold := Parse.file(Lexed.new(source))!
		assert *tree == *cold.tree
	}
	broken := base.replace('return 1', 'return "unterminated')
	assert before.reparse(broken, Change.between(base, broken)) == none
}

fn test_reparse_shifts_unrelated_diagnostics_and_nested_function_contexts() {
	base := 'fn earlier() { \x01 }\n' +
		'$if linux {\nfn f(x int) int { return x }\n}\nfn broken( {\x01'
	before := Parse.file(Lexed.new(base))!
	assert before.diagnostics.len > 0
	assert before.lexical.len == 2
	forms := ['// doc\n' + base, base.replace('return x', 'return x + 123')]
	for source in forms {
		change := Change.between(base, source)
		tree := before.reparse(source, change)?
		updated := before.revise(source)!
		cold := Parse.file(Lexed.new(source))!
		assert *tree == *cold.tree
		assert *updated.tree == *cold.tree
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
	}
}

fn test_leading_reparse_rejects_declarations_and_lexical_errors() {
	base := 'fn first() {}\nfn second() {}\n'
	before := Parse.file(Lexed.new(base))!
	prefixes := ['const added = 1\n', '/* unterminated', '\x01\n']
	for prefix in prefixes {
		source := prefix + base
		change := Change.between(base, source)
		assert before.reparse(source, change) == none
		updated := before.revise(source)!
		cold := Parse.file(Lexed.new(source))!
		assert *updated.tree == *cold.tree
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

fn test_leading_edits_cannot_extend_comments_into_reused_declarations() {
	cases := {
		'// prefix fn first() {}':    '// prefix\nfn first() {}'
		'// prefixfn first() {}':     '// prefix\nfn first() {}'
		'// prefix\xccfn first() {}': '// prefix\nfn first() {}'
		'// prefix fn firs':          '// prefix\nfn firs'
		'// prefixfn firs':           '// prefix\nfn firs'
		'// prefix\xccfn firs':       '// prefix\nfn firs'
	}
	for source, original in cases {
		before := Parse.file(Lexed.new(original))!
		change := Change.between(original, source)
		assert before.reparse(source, change) == none
		updated := before.revise(source)!
		cold := Parse.file(Lexed.new(source))!
		assert *updated.tree == *cold.tree
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
		assert before.tree.source == original
	}
}

fn assert_entry_revisions(entry EntryPoint, sources []string) {
	parsed := entry.parse(Lexed.new(sources[0])) or { panic(err) }
	unchanged := parsed.revise(sources[0]) or { panic(err) }
	assert unchanged == parsed
	for source in sources[1..] {
		updated := parsed.revise(source) or { panic(err) }
		cold := entry.parse(Lexed.new(source)) or { panic(err) }
		assert *updated.tree == *cold.tree
		assert updated.diagnostics == cold.diagnostics
	}
}

fn test_reparse_tail_validates_a_stable_declaration_before_replacement() {
	base := 'module app\nfn first() {}\nfn last() {}\n'
	parsed := Parse.file(Lexed.new(base))!
	forms := [
		base + '\nfn added() {}\n',
		base.replace('fn last() {}', 'struct Last { value int }'),
		base.replace('fn last() {}\n', ''),
		base + '\$if linux { fn added() {} }\n',
		base + 'const value = fn () int { return 1 }\n',
	]
	for source in forms {
		change := Change.between(base, source)
		tree := parsed.reparse_tail(source, change) or { panic(source) }
		cold := Parse.file(Lexed.new(source))!
		assert *tree == *cold.tree
		assert parsed.tree.source == base
	}
	broken := base + 'fn incomplete( '
	assert parsed.reparse_tail(broken, Change.between(base, broken)) == none
}

fn test_disjoint_prefix_and_tail_edits_preserve_diagnostics_and_old_trees() {
	base := 'module app\nfn first() {}\nfn last() {}\n'
	forms := [
		base,
		'// 😀\n' + base + '\nfn added() {}\n',
		base + '\nfn added() {}\n',
		'/* outer /* nested */ */\n' + base,
		base + 'fn incomplete( ',
		'// prefix\n' + base,
		'/* unterminated' + base,
		base,
	]
	mut previous := Parse.file(Lexed.new(base))!
	for source in forms {
		old_text := previous.tree.source
		updated := previous.revise(source)!
		cold := Parse.file(Lexed.new(source))!
		assert *updated.tree == *cold.tree
		assert updated.lexical == cold.lexical
		assert updated.diagnostics == cold.diagnostics
		assert previous.tree.source == old_text
		previous = updated
	}
}
