module main

import modules.lexer { Lexed }
import modules.parser { EntryPoint }
import time

fn (b Benchmark) run_parser() ! {
	argument := "f(x[lo..hi], '中\${value:08.2f}').field"
	source := 'call(' + (argument + ',\n').repeat(2000) + ')'
	b.parse_sample(source, .expression, true)!
	parameter := 'fn(map[string][]T, Box[?&T]) !(T, string)'
	types := 'fn(' + (parameter + ',\n').repeat(2000) + ')'
	b.parse_sample(types, .type_expression, true)!
	b.run_files()!
	b.run_runtime()!
	b.run_grammar()!
	b.run_recovery()!
}

fn (b Benchmark) run_files() ! {
	function := 'fn sample(x int) int { y := x + 1; return y }\n'
	file := 'module sample\n' + function.repeat(2000)
	b.parse_sample(file, .file, true)!
	aggregate := 'struct Sample[T] {\n Base[T]\n' +
		'pub mut:\n value T\n bytes []u8\n size int = 2 + 3\n' +
		' nested struct { value T }\n}\n' +
		'enum Status as u8 { ready; done = 2 }\n' +
		'union Number { i i64; f f64 }\n' +
		'interface Reader { read(buffer []u8) !int\n close() }\n'
	b.parse_sample(aggregate.repeat(1000), .file, true)!
	control := 'fn walk(items []int) {\n' +
		' for i, value in items {\n' +
		'  if value > 0 { consume(i) } else { continue }\n' +
		' }\n' +
		' for i := 0; i < 100; i++ { consume(i) }\n' +
		'}\n'
	b.parse_sample(control.repeat(1000), .file, true)!
	matching := 'fn classify(value int) int {\n' +
		' return match value {\n' +
		'  0, 1 { 10 }\n' +
		'  2 ... 9 { 20 }\n' +
		'  else { 30 }\n' +
		' }\n}\n'
	b.parse_sample(matching.repeat(1000), .file, true)!
	effects := 'fn work() {\n' +
		' defer { release() }\n' +
		' defer(fn) { finish() }\n' +
		' value := unsafe { fetch() }\n' +
		' assert value > 0, describe(value)\n' +
		'}\n'
	b.parse_sample(effects.repeat(1000), .file, true)!
	handlers := 'fn work() {\n' +
		' value := fetch() or { return }\n' +
		' pointer := &items[key] or { fallback }\n' +
		' result := 1 + fetch() or { 0 } * value\n' +
		' assert !ready() or { false }\n' +
		'}\n'
	b.parse_sample(handlers.repeat(1000), .file, true)!
	closures := 'fn work() {\n' +
		' callback := fn [value, mut total] (item int) int {\n' +
		'  defer { release() }\n' +
		'  return item + value\n' +
		' }\n' +
		' consume(callback, fn (item int) int { return item * 2 })\n' +
		'}\n'
	b.parse_sample(closures.repeat(1000), .file, true)!
	globals := '__global (\n' +
		' count int\n' +
		' volatile C.status u32 = 0\n' +
		' lookup map[string][]?int\n' +
		' callback fn (int) int = fn (value int) int { return value }\n' +
		' initial = fetch() or { 0 }\n' +
		')\n'
	b.parse_sample(globals.repeat(1000), .file, true)!
	attributes := "@[deprecated(msg: 'use next', after: '2026'); inline]\n" +
		'pub fn old(value int) int { return value }\n' +
		'@[if linux && custom ?]\nfn next() {}\n'
	b.parse_sample(attributes.repeat(1000), .file, true)!
	members := 'struct Item {\n' +
		" value int = 1 @[json: 'v'; required]\n" +
		' nested struct { size int @[custom] } @[custom]\n}\n' +
		'enum State { ready @[custom]; done = 2 @[custom] }\n' +
		'interface Reader { read() !int @[custom] }\n'
	b.parse_sample(members.repeat(1000), .file, true)!
}

fn (b Benchmark) parse_sample(source string, entry EntryPoint, valid bool) ! {
	input := Lexed.new(source)
	batch := Benchmark{int_max(1, b.iterations / 1000)}
	mut samples := []i64{}
	mut checksum := i64(0)
	for sample in 0 .. 8 {
		watch := time.new_stopwatch()
		for _ in 0 .. batch.iterations {
			parsed := entry.parse(input)!
			assert (parsed.diagnostics.len == 0) == valid
			checksum += parsed.tree.root().end
		}
		elapsed := watch.elapsed().nanoseconds()
		if sample > 0 {
			samples << elapsed
		}
	}
	batch.report('parser/${entry}/events+tree', samples)
	println('parser source=${source.len} bytes; tokens=${input.kinds.len}')
	iterations := batch.iterations
	println('parser checksum=${checksum}; iterations/sample=${iterations}')
}
