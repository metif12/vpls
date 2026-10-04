module main

fn (b Benchmark) run_runtime() ! {
	flow := 'fn work() {\n' +
		' static mut count := 0\n' +
		' callback := |x| dump(x + sizeof[[]int]())\n' +
		' if mut a, b := fetch() { consume(a, b) }\n' +
		' lock state; rlock other { output <- count }\n' +
		' select {\n' +
		'  value := <-input { consume(value) }\n' +
		'  output <- count { sent() }\n' +
		'  timeout * 2 { expired() }\n' +
		'  else { idle() }\n' +
		' }\n' +
		' spawn run()\n' +
		' consume(mut count, shared state, ...items)\n' +
		' object\n .method()\n goto done\n done: return\n}\n'
	b.parse_sample(flow.repeat(1000), .file, true)!
	declarations := 'struct Item[T] implements Reader[T], pkg.Writer {\n' +
		'pub module_mut:\n volatile state int @[custom]\n}\n' +
		'interface Reader { read[T](value T) !T }\n' +
		'fn (self Item) +(other Item) Item { return self }\n' +
		'fn (self Item) [](index int) int { return index }\n'
	b.parse_sample(declarations.repeat(1000), .file, true)!
}
