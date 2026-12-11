module main

import modules.parser { Parse }
import modules.testkit.syntax { SyntaxModel }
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

fn Campaign.handler_expression() !&Parse {
	ending := rand.element(source_line_endings)!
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
	parsed := SyntaxModel.valid(source, .expression)!
	mut actual := []string{}
	mut blocks := 0
	mut walk := parsed.tree.walk()
	for {
		element := walk.node() or { break }
		blocks += int(element.kind == .block)
		if element.kind != .or_expression { continue }
		mut children := element.children()
		receiver := children.next() or { panic('missing handler receiver') }
		actual << receiver.text().trim_space()
	}
	assert actual == expected, source
	assert blocks == depth
	return parsed
}
