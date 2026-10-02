module main

import strings

fn (b Benchmark) run_concurrency_regions() ! {
	for count in [10, 1000] {
		b.concurrent_size(count)!
	}
}

fn (b Benchmark) concurrent_size(count int) ! {
	header := 'import lib as api\nfn f(ch chan int, state int) {'
	selected := header + 'select { value := <-ch {'.repeat(count) +
		'api.make()\nx := api.Item{}' + '} else {} }'.repeat(count) + '}'
	b.body_name_case(selected, 'select/${count}')!
	locked := header + 'lock state {'.repeat(count) +
		'api.make()\nx := api.Item{}' + '}'.repeat(count) + '}'
	b.body_name_case(locked, 'lock/${count}')!
	mut assembled := strings.new_builder(count * 80)
	assembled.write_string(header)
	for _ in 0 .. count {
		assembled.write_string('asm amd64 { nop\n; =r (state)\n')
		assembled.write_string('; r (api.make())\nr (api.Item{})\n}\n')
	}
	assembled.write_string('}')
	b.body_name_case(assembled.str(), 'asm/${count}')!
}
