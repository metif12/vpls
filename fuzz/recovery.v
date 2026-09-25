module main

import modules.lexer { Lexed }
import rand
import strings

const recovery_tokens = [
	'fn',
	'struct',
	'type',
	'mut',
	'$if',
	'$match',
	'else',
	'in',
	'x',
	'sql db',
	'asm amd64',
	'(',
	')',
	'[',
	']',
	'{',
	'}',
	',',
	':',
	';',
	'\n',
	'\r\n',
	'"😀"',
]!

fn Campaign.recovery_sequence() ! {
	count := 1 + rand.intn(32)!
	mut source := strings.new_builder(count * 4)
	for _ in 0 .. count {
		index := rand.intn(recovery_tokens.len)!
		source.write_string(recovery_tokens[index])
		source.write_u8(` `)
	}
	Campaign.parse_source(Lexed.new(source.str()))!
}
