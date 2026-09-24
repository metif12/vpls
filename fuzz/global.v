module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Kind }
import modules.testkit.syntaxmodel { SyntaxModel }
import modules.testkit.syntaxshape { Shape }
import rand
import strings

const global_tails = [
	' int',
	' map[string][]?int',
	' fn (int) !int',
	' = 1 + 2',
	' int = fetch() or { 0 }',
	' = fn (value int) int { return value }',
	' = if ready { 1 } else { 2 }',
]

const global_qualifiers = ['', 'pub ', 'const ', 'volatile ', 'pub mut ']

struct GlobalSample {
mut:
	source   strings.Builder = strings.new_builder(0)
	names    []string
	bindings []string
	lists    int
}

fn (mut s GlobalSample) declaration(group int, ending string) ! {
	grouped := rand.intn(2)! == 0
	count := if grouped { rand.intn(8)! } else { 1 }
	s.source.write_string('__global ')
	if grouped {
		s.source.write_u8(`(`)
		s.source.write_string(ending)
		s.lists++
	}
	for index in 0 .. count {
		prefix := if rand.intn(3)! == 0 { 'C.' } else { '' }
		name := '${prefix}g${group}_${index}'
		qualifier := global_qualifiers[rand.intn(global_qualifiers.len)!]
		tail := global_tails[rand.intn(global_tails.len)!]
		binding := qualifier + name + tail
		s.source.write_string(binding)
		s.source.write_string(ending)
		s.names << name
		s.bindings << binding
	}
	if grouped {
		s.source.write_u8(`)`)
		s.source.write_string(ending)
	}
}

fn Campaign.global_declarations() ! {
	ending := ['\n', '\r\n', '\r'][rand.intn(3)!]
	groups := 1 + rand.intn(8)!
	mut sample := GlobalSample{}
	for group in 0 .. groups {
		sample.declaration(group, ending)!
	}
	sample.source.write_string('pub fn next() {}')
	sample.names << 'next'
	source := sample.source.str()
	input := Lexed.new(source)
	parsed := Parse.file(input)!
	assert parsed.diagnostics.len == 0, source
	model := SyntaxModel{ input: input, entry: .file }
	model.verify(parsed)
	model.deterministic(parsed)!
	text_kinds := [Kind.declaration_name, .global_binding]
	shape := Shape.new(parsed.tree, text_kinds)
	assert shape.texts[.declaration_name] == sample.names
	assert shape.texts[.global_binding] == sample.bindings
	assert shape.kinds.filter(it == .global_declaration).len == groups
	assert shape.kinds.filter(it == .global_list).len == sample.lists
	bytes := Campaign.mutate(source.bytes())!
	Campaign.parse_source(Lexed.new(bytes.bytestr()))!
}
