module parser

import modules.lexer { Lexed }
import modules.syntax

fn test_simple_expression_is_lossless() {
	source := ' /*before*/ a + 2 * b //after\n'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	assert parsed.lexical.len == 0
	assert parsed.tree.root().text() == source
	mut rebuilt := ''
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind == .token {
			rebuilt += element.text()
		}
	}
	assert rebuilt == source
}

fn test_binary_precedence_and_associativity() {
	left_nested := [
		syntax.Kind.binary_expression,
		.binary_expression,
		.name,
		.name,
		.name,
	]
	right_nested := [
		syntax.Kind.binary_expression,
		.name,
		.binary_expression,
		.name,
		.name,
	]
	cases := {
		'a + b * c':   right_nested
		'a - b - c':   left_nested
		'a ** b ** c': right_nested
		'a | b ^ c':   left_nested
		'a << b * c':  left_nested
	}
	for source, expected in cases {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0
		mut actual := []syntax.Kind{}
		mut walk := parsed.tree.walk()
		for element in walk {
			if element.kind !in [.root, .token] {
				actual << element.kind
			}
		}
		assert actual == expected, source
	}
}

fn test_postfix_and_delimited_expressions() {
	sources := [
		'f()',
		'f(a,b,)',
		'-f(a)[0].field?',
		'a[..]',
		'a[1..]',
		'a[..n]',
		'a[lo..hi]',
		'a#[0]',
		'.red',
		'x.type',
		'a!in b',
		'a!is T',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
		assert parsed.tree.root().text() == source
	}
}

fn test_nested_string_interpolation() {
	source := "'hello \${f('inner \${x}'):08.2f}'"
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	assert parsed.tree.root().text() == source
	mut formats := 0
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind == .format_spec {
			assert element.text() == ':08.2f'
			formats++
		}
	}
	assert formats == 1
}

fn test_missing_nodes_do_not_invent_source_bytes() {
	sources := [
		'',
		'f(,x)',
		'f(a b)',
		'(a + )',
		'f(a',
		'a[',
		'a.',
		"'\${x",
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len > 0, source
		assert parsed.tree.root().text() == source
		mut missing := 0
		mut walk := parsed.tree.walk()
		for element in walk {
			if element.kind == syntax.Kind.missing {
				assert element.start == element.end
				missing++
			}
		}
		assert missing > 0, source
	}
}

fn test_deep_expressions_do_not_use_the_call_stack() {
	depth := 10000
	sources := [
		'('.repeat(depth) + 'x' + ')'.repeat(depth),
		'- '.repeat(depth) + 'x',
		'x ** '.repeat(depth) + 'x',
		'f('.repeat(depth) + 'x' + ')'.repeat(depth),
		"'\${".repeat(depth) + 'x' + "}'".repeat(depth),
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0
		assert parsed.tree.root().end == source.len
	}
}

fn test_missing_delimiters_preserve_outer_context() {
	source := 'f(a[0, b, c)'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].expected == .right_bracket
	mut calls := 0
	mut names := []string{}
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind == .call_expression {
			calls++
		}
		if element.kind == .name {
			names << element.text().trim_space()
		}
	}
	assert calls == 1
	assert names == ['f', 'a', 'b', 'c']
}

fn test_trivia_ownership_and_unknown_syntax_are_explicit() {
	source := ' /* lead */ x /* tail */ ; next'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 1
	assert parsed.diagnostics[0].code == .unexpected_token
	mut children := parsed.tree.root().children()
	mut texts := []string{}
	for child in children {
		if child.kind != .token {
			texts << child.text()
		}
	}
	assert texts == ['x /* tail */ ', '; next']
}

fn test_precedence_across_all_binary_levels() {
	source := 'a || b && c == d + e * f ** g'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	mut expressions := []string{}
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind == .binary_expression {
			expressions << element.text().trim_space()
		}
	}
	expected := [
		source,
		'b && c == d + e * f ** g',
		'c == d + e * f ** g',
		'd + e * f ** g',
		'e * f ** g',
		'f ** g',
	]
	assert expressions == expected
}

fn test_deep_incomplete_input_unwinds_without_recursion() {
	depth := 10000
	source := 'f('.repeat(depth) + 'x'
	parsed := Parse.expression(Lexed.new(source))!
	assert parsed.diagnostics.len == depth
	assert parsed.tree.root().end == source.len
	for diagnostic in parsed.diagnostics {
		assert diagnostic.expected == .right_paren
		assert diagnostic.start == source.len
		assert diagnostic.end == source.len
	}
}
