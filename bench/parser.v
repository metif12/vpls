module main

import modules.lexer { Lexed }
import modules.parser { Parse }
import time

fn (b Benchmark) run_parser() ! {
	argument := "f(x[lo..hi], '中\${value:08.2f}').field"
	source := 'call(' + (argument + ',\n').repeat(2000) + ')'
	input := Lexed.new(source)
	batch := Benchmark{int_max(1, b.iterations / 1000)}
	mut samples := []i64{}
	mut checksum := i64(0)
	for sample in 0 .. 8 {
		watch := time.new_stopwatch()
		for _ in 0 .. batch.iterations {
			parsed := Parse.expression(input)!
			assert parsed.diagnostics.len == 0
			checksum += parsed.tree.root().end
		}
		elapsed := watch.elapsed().nanoseconds()
		if sample > 0 {
			samples << elapsed
		}
	}
	batch.report('parser/events+tree', samples)
	println('parser source=${source.len} bytes; tokens=${input.kinds.len}')
	println('parser checksum=${checksum}; iterations/sample=${batch.iterations}')
}
