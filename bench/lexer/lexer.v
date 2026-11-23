module main

import modules.lexer { Kind, Lexed }

fn (b Benchmark) run_lexer() ! {
	line := "fn sample(x int) { println('中文😀 \${x:08.2f}') }\r\n"
	source := line.repeat(10000)
	batch := b.scaled(1000)
	mut sampling := Sampling{ batch: batch }
	mut checksum := i64(0)
	for sampling.next() {
		lexed := Lexed.new(source)
		checksum += lexed.kinds.len
		if lexed.diagnostics.len != 0 {
			return error('lexer benchmark produced unexpected diagnostics')
		}
	}
	sampling.report('lexer/full')
	lexed := Lexed.new(source)
	offset_width := if u64(source.len) <= u64(max_u32) {
		int(sizeof(u32))
	} else {
		int(sizeof(int))
	}
	token_width := int(sizeof(Kind)) + offset_width
	bytes := lexed.kinds.len * token_width + offset_width
	println('lexer source=${source.len} bytes; tokens=${lexed.kinds.len}')
	println('lexer token payload=${bytes} bytes; kind size=${sizeof(Kind)}')
	println('lexer checksum=${checksum}; iterations/sample=${batch.iterations}')
}
