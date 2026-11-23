module ast

import modules.parser { EntryPoint }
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
		parsed := EntryPoint.file.source(source)!
		names := initializer_names(parsed.tree)
		assert names.join(',') == expected, statement
	}
}

fn initializer_names(tree &syntax.Tree) []string {
	mut names := []string{}
	for node in tree.walk() {
		initializer := Initializer.cast(node) or { continue }
		names << binding_names(initializer.names)
	}
	return names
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
	parsed := EntryPoint.file.source(content)!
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
	parsed := EntryPoint.file.source(content)!
	mut names := []string{}
	for node in parsed.tree.walk() {
		initializer := Initializer.cast(node) or { continue }
		names << binding_names(initializer.names)
	}
	assert names.len == 0
}

fn test_initializer_values_require_one_binding_and_one_expression() {
	forms := {
		'item := Record{}':              true
		'mut item := api.Record[int]{}': true
		'a, b := Record{}':              false
		'item := Record{}, Record{}':    false
		'item := call(Record{})':        true
		'item := []Record{}':            true
		'item := &Record{}':             true
		'item := if true { Record{} }':  true
	}
	for statement, expected in forms {
		parsed := EntryPoint.file.source('fn f() { ${statement} }')!
		mut nodes := parsed.tree.walk()
		node := nodes.seek(.local_declaration)?
		initializer := Initializer.cast(node)?
		assert (initializer.value() != none) == expected, statement
	}
}
