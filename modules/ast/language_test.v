module ast

import modules.lexer { Lexed }
import modules.parser { Parse }

fn test_reflection_views_separate_bindings_iterable_and_body() {
	content := 'fn f[T]() { $for index, field in T.fields { use(field) } }'
	parsed := Parse.file(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	mut loops := 0
	for node in parsed.tree.walk() {
		view := ReflectionLoop.cast(node) or { continue }
		loops++
		assert view.iterable.text().trim_space() == 'T.fields'
		assert view.body.kind == .comptime_block
		mut bindings := view.bindings
		assert bindings.next()?.token.text() == 'index'
		assert bindings.next()?.token.text() == 'field'
		assert bindings.next() == none
	}
	assert loops == 1
}

fn test_reflection_views_do_not_construct_an_iterable_from_a_missing_operand() {
	for header in ['\$for field in', '\$for field', '\$for in'] {
		parsed := Parse.file(Lexed.new('fn f() { ${header} {} }'))!
		for node in parsed.tree.walk() {
			assert ReflectionLoop.cast(node) == none
		}
	}
}

fn test_sql_regions_keep_field_syntax_out_of_host_code() {
	content := 'sql db { select field from Row where field == value\n' +
		'limit size offset start\ninsert value into Row\n' +
		'dynamic update Row set changes\nupdate Row set field = value }'
	parsed := Parse.expression(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	mut regions := map[string]SqlRegionKind{}
	for node in parsed.tree.walk() {
		view := SqlRegion.cast(node) or { continue }
		regions[node.text().trim_space()] = view.kind
	}
	expected := {
		'from Row':                       SqlRegionKind.table
		'limit size':                     SqlRegionKind.host
		'offset start':                   SqlRegionKind.host
		'insert value into Row':          SqlRegionKind.host
		'into Row':                       SqlRegionKind.table
		'dynamic update Row set changes': SqlRegionKind.host
		'set changes':                    SqlRegionKind.host
		'update Row set field = value':   SqlRegionKind.host
	}
	for text, kind in expected {
		assert regions[text] or { panic(text) } == kind
	}
	assert 'where field == value' !in regions
	assert 'set field = value' !in regions
}

fn test_enum_views_own_member_regions_including_implicit_values() {
	content := 'enum Code { first = base\nsecond\nthird = first }'
	parsed := Parse.file(Lexed.new(content))!
	mut nodes := parsed.tree.walk()
	enumeration := EnumBody.cast(nodes.seek(.enum_declaration)?)?
	assert enumeration.syntax.kind == .member_list
	assert enumeration.syntax.text().trim_space() ==
		'{ first = base\nsecond\nthird = first }'
}
