module ast

import modules.lexer { Lexed }
import modules.parser { Parse }

fn test_value_initializers_select_only_declaration_values() {
	content := 'const callback = fn (x int) int { return x }\n' +
		'__global ( size int = count\n plain int )\n' +
		'struct Box { field int = factory()\n empty int }'
	parsed := Parse.file(Lexed.new(content))!
	assert parsed.diagnostics.len == 0
	mut values := []string{}
	for node in parsed.tree.walk() {
		initializer := ValueInitializer.cast(node) or { continue }
		values << initializer.syntax.text().trim_space()
	}
	expected := ['fn (x int) int { return x }', 'count', 'factory()']
	assert values == expected
}

fn test_array_entries_classify_regions_and_exclude_unknown_labels() {
	content := '[]int{cap: capacity, init: index, len: size, unknown: other}'
	parsed := Parse.expression(Lexed.new(content))!
	mut kinds := []ArrayEntryKind{}
	mut values := []string{}
	for node in parsed.tree.walk() {
		entry := ArrayEntry.cast(node) or { continue }
		kinds << entry.kind
		mut walk := entry.values
		values << walk.node()?.text().trim_space()
		assert walk.node() == none
	}
	expected := [ArrayEntryKind.dimension, .element, .dimension]
	assert kinds == expected
	assert values == ['capacity', 'index', 'size']
}

fn test_missing_initializer_operators_never_invent_value_views() {
	content := 'const x\n__global x int\nstruct S { x int }'
	parsed := Parse.file(Lexed.new(content))!
	for node in parsed.tree.walk() {
		assert ValueInitializer.cast(node) == none
	}
}
