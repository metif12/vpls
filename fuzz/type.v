module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import rand
import tests.support.syntaxmodel { SyntaxModel }

const type_wrappers = {
	'[]':          Kind.array_type
	'& ':          .reference_type
	'?':           .option_type
	'!':           .result_type
	'chan ':       .channel_type
	'thread ':     .thread_type
	'map[string]': .map_type
	'Box[':        .generic_type
	'fn() ':       .function_type
	'(':           .parenthesized_type
}

const type_prefixes = type_wrappers.keys()

fn Campaign.type_expression() ! {
	mut source := 'T'
	mut expected := [Kind.named_type]
	for _ in 0 .. 1 + rand.intn(12)! {
		prefix := type_prefixes[rand.intn(type_prefixes.len)!]
		kind := type_wrappers[prefix]
		suffix := match kind {
			.generic_type { ']' }
			.parenthesized_type { ')' }
			else { '' }
		}
		source = prefix + source + suffix
		match kind {
			.generic_type, .map_type { expected.insert(0, .named_type) }
			.function_type { expected.insert(0, .parameter_list) }
			else {}
		}
		expected.insert(0, kind)
	}
	input := Lexed.new(source)
	parsed := Parse.type_expression(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .type_expression }
	model.verify(parsed)
	model.deterministic(parsed)!
	mut actual := []Kind{}
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind !in [.root, .token] {
			actual << element.kind
		}
	}
	assert actual == expected, source
	predicate := Lexed.new('value is ${source}')
	assert Parse.expression(predicate)!.diagnostics.len == 0, source
	bytes := Campaign{}.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
