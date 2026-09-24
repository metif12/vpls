module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const handler_wrappers = [
	'',
	'!',
	'-',
	'&',
	'left + ',
	'left * ',
]

const handler_receivers = ['value', 'fetch()', 'items[key]']

fn Campaign.handler_expression() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	depth := 1 + rand.intn(12)!
	mut builder := strings.new_builder(0)
	mut expected := []string{}
	for _ in 0 .. depth {
		prefix := handler_wrappers[rand.intn(handler_wrappers.len)!]
		receiver := handler_receivers[rand.intn(handler_receivers.len)!]
		builder.write_string(prefix)
		builder.write_string(receiver)
		builder.write_string(ending)
		builder.write_string('or {')
		builder.write_string(ending)
		expected << if prefix == '&' { '&' + receiver } else { receiver }
	}
	builder.write_string('fallback')
	builder.write_string(ending)
	for _ in 0 .. depth {
		builder.write_u8(`}`)
		builder.write_string(ending)
	}
	source := builder.str()
	input := Lexed.new(source)
	parsed := Parse.expression(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input }
	model.verify(parsed)
	model.deterministic(parsed)!
	mut actual := []string{}
	mut walk := parsed.tree.walk()
	for element in walk {
		if element.kind != .or_expression {
			continue
		}
		mut children := element.children()
		receiver := children.next() or { panic('missing handler receiver') }
		actual << receiver.text().trim_space()
	}
	assert actual == expected, source
	shape := Shape.new(parsed.tree, [])
	assert shape.kinds.filter(it == .block).len == depth
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
