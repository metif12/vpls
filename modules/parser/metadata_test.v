module parser

import modules.lexer { Lexed }
import modules.testkit.syntaxshape { Shape }

fn test_prefix_metadata_and_contextual_member_names() {
	source := 'struct Item {\n@[required]\ntype int\n' +
		'@[custom]\nData [4]u8\n}\n' +
		'__global (\n@[weak]\nvalue int = 1 @[mark]\n)\n' +
		'interface Reader { content []Item\nread[T](value T) T }\n' +
		'fn (item Item) select() int { return item.type }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0, parsed.diagnostics.str()
	shape := Shape.new(parsed.tree, [.attribute, .field_declaration])
	assert shape.texts[.attribute] == ['required', 'custom', 'weak', 'mark']
	expected := [
		'@[required]\ntype int',
		'@[custom]\nData [4]u8',
		'content []Item',
	]
	assert shape.texts[.field_declaration] == expected
}

fn test_lifetimes_and_parenthesized_types_are_structured() {
	types := [
		'&^a Item',
		'Box[^a, T]',
		'(int, string)',
		'fn (int, value string, ...u8) !(int, string)',
		'map',
		'chan',
	]
	for source in types {
		parsed := Parse.type_expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, source
	}
	source := 'fn borrow[^a, T](value &^a T) &^a T { return value }'
	parsed := Parse.file(Lexed.new(source))!
	assert parsed.diagnostics.len == 0
	shape := Shape.new(parsed.tree, [.lifetime])
	assert shape.texts[.lifetime] == ['^a', '^a', '^a']
	assert shape.kinds.filter(it == .lifetime_type).len == 2
}

fn test_anonymous_parameters_and_complex_match_patterns() {
	sources := [
		'fn (int, []string, fn (int) int) {}',
		'fn (shared values []int, value T) {}',
		'match value { []int {} map[string]int {} fn (int) int {} else {} }',
		'match value { Value {} &Item {} else {} }',
		'match [1, 2]! { [1, 2]! {} else {} }',
	]
	for source in sources {
		parsed := Parse.expression(Lexed.new(source))!
		assert parsed.diagnostics.len == 0, '${source}: ${parsed.diagnostics}'
	}
}

fn test_scripts_forward_signatures_and_local_types() {
	source := 'const C.LIMIT int\nfn declared(value int) int\n' +
		'@[use_once]\n#include <header.h>\n' +
		'mut values := []int{}\nvalues << 1\n' +
		'fn main() { struct Local { a int b int }\n' +
		'assert 2 in 1 .. 4\nmut ok := false\nok ||= true\n' +
		'type := 33\nassert type == 33 }'
	assert Parse.file(Lexed.new(source))!.diagnostics.len == 0
	broken := '__global (value = fn () {\nstruct Local {}'
	parsed := Parse.file(Lexed.new(broken))!
	assert parsed.diagnostics.len > 0
	shape := Shape.new(parsed.tree, [.struct_declaration])
	assert shape.texts[.struct_declaration] == ['struct Local {}']
}
