module ast

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }

fn test_initializer_binding_views_distinguish_names_from_expressions() {
	forms := {
		'a, b := pair()':              'a,b'
		'for key, mut value in xs {}': 'key,value'
		'if mut a, b := pair() {}':    'a,b'
		'if a := one() {}':            'a'
		'if object.field := one() {}': ''
	}
	for statement, expected in forms {
		source := 'fn f() { ${statement} }'
		parsed := Parse.file(Lexed.new(source))!
		mut names := []string{}
		for node in parsed.tree.walk() {
			initializer := Initializer.cast(node) or { continue }
			names << binding_names(initializer.names)
		}
		assert names.join(',') == expected, statement
	}
}

fn binding_names(node syntax.Element) []string {
	mut names := []string{}
	for binding in Binding.names(node) {
		names << binding.token.text()
	}
	return names
}

fn test_capture_and_lambda_views_keep_modifier_and_name_boundaries() {
	content := 'fn f() { cb := fn [mut total, @type] () {}\n' +
		'call(|mut x, y| x + y) }'
	parsed := Parse.file(Lexed.new(content))!
	mut names := []string{}
	for node in parsed.tree.walk() {
		if node.kind !in [Kind.closure_binding, .lambda_parameter] {
			continue
		}
		binding := Binding.cast(node)?
		names << binding.token.text()
	}
	assert names == ['total', '@type', 'x', 'y']
}

fn test_initializer_views_reject_missing_operators_and_member_targets() {
	content := 'fn f() { mut broken\nif thing.member := next() {} }'
	parsed := Parse.file(Lexed.new(content))!
	mut names := []string{}
	for node in parsed.tree.walk() {
		initializer := Initializer.cast(node) or { continue }
		names << binding_names(initializer.names)
	}
	assert names.len == 0
}

fn test_constructor_type_seeds_require_one_binding_and_one_value() {
	forms := {
		'item := Record{}':              true
		'mut item := api.Record[int]{}': true
		'a, b := Record{}':              false
		'item := Record{}, Record{}':    false
		'item := call(Record{})':        false
		'item := []Record{}':            false
		'item := &Record{}':             false
		'item := if true { Record{} }':  false
	}
	for statement, expected in forms {
		parsed := Parse.file(Lexed.new('fn f() { ${statement} }'))!
		mut nodes := parsed.tree.walk()
		node := nodes.seek(.local_declaration)?
		initializer := Initializer.cast(node)?
		assert (initializer.construction() != none) == expected, statement
	}
}
