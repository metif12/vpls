module main

import modules.lexer { Kind, Lexed }
import time

fn (b Benchmark) run_lexer() {
	line := "fn sample(x int) { println('中文😀 \${x:08.2f}') }\r\n"
	source := line.repeat(10000)
	batch := Benchmark{int_max(1, b.iterations / 1000)}
	mut samples := []i64{}
	mut checksum := i64(0)
	for sample in 0 .. 8 {
		watch := time.new_stopwatch()
		for _ in 0 .. batch.iterations {
			lexed := Lexed.new(source)
			checksum += lexed.kinds.len
			assert lexed.diagnostics.len == 0
		}
		elapsed := watch.elapsed().nanoseconds()
		if sample > 0 {
			samples << elapsed
		}
	}
	batch.report('lexer/full', samples)
	lexed := Lexed.new(source)
	bytes := lexed.kinds.len * int(sizeof(Kind) + sizeof(int)) + int(sizeof(int))
	println('lexer source=${source.len} bytes; tokens=${lexed.kinds.len}')
	println('lexer token payload=${bytes} bytes; kind size=${sizeof(Kind)}')
	println('lexer checksum=${checksum}; iterations/sample=${batch.iterations}')
}
