module main

fn (b Benchmark) run_recovery() ! {
	depth := 10000
	postfix := 'value' + '!'.repeat(depth)
	missing := 'f('.repeat(depth) + 'value'
	types := '?[]'.repeat(depth) + 'T'
	mixed := 'f([Box{value: ('.repeat(1000) + 'value' + ')}])'.repeat(1000)
	b.parse_sample(postfix, .expression, true)!
	b.parse_sample(missing, .expression, false)!
	b.parse_sample(types, .type_expression, true)!
	b.parse_sample(mixed, .expression, true)!
	closure := 'fn [capture] () int { return '.repeat(1000)
	closed := closure + 'value' + ' }'.repeat(1000)
	b.parse_sample(closed, .expression, true)!
}
