module main

import strings

fn (b Benchmark) run_language_regions() ! {
	for count in [10, 1000] {
		b.language_size(count)!
	}
}

fn (b Benchmark) language_size(count int) ! {
	mut enumeration := strings.new_builder(count * 60)
	enumeration.write_string('import lib as api\nconst make = 1\nenum Code {\n')
	for index in 0 .. count {
		enumeration.write_string('value${index} = make + sizeof(api.Item)\n')
	}
	enumeration.write_string('}')
	b.body_name_case(enumeration.str(), 'enum/${count}')!
	header := 'import lib as api\nfn f[T](db int) {'
	statement := 'sql db { insert api.make() into api.Item }\n'
	query := header + statement.repeat(count) + '}'
	b.body_name_case(query, 'sql/${count}')!
	reflection := header + '\$for field in T.fields {'.repeat(count) +
		'api.make()\nx := api.Item{}' + '}'.repeat(count) + '}'
	b.body_name_case(reflection, 'reflection/${count}')!
}
