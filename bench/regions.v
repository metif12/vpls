module main

import strings

fn (b Benchmark) run_regions() ! {
	for count in [10, 1000] {
		b.region_size(count)!
	}
}

fn (b Benchmark) region_size(count int) ! {
	header := 'import lib as api\n'
	mut initializers := strings.new_builder(count * 70)
	initializers.write_string(header)
	for slot in 0 .. count {
		initializers.write_string('const cb${slot} = fn () { ')
		initializers.write_string('api.make()\nx := api.Item{} }\n')
	}
	b.body_name_case(initializers.str(), 'initializers/${count}')!
	aggregate := header + 'fn f[T]() { x := struct {' +
		'field struct {'.repeat(count) + 'value api.Item = api.make()' +
		'}'.repeat(count) + '}{} }'
	b.body_name_case(aggregate, 'aggregates/${count}')!
	arrays := header + 'fn f(index int) { x := ' +
		'[]api.Item{len: index, init: '.repeat(count) + 'api.make()' +
		'}'.repeat(count) + ' }'
	b.body_name_case(arrays, 'arrays/${count}')!
}
