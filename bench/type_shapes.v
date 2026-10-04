module main

fn (b Benchmark) run_type_shapes() ! {
	for count in [10, 1000] {
		b.type_shape_size(count)!
	}
}

fn (b Benchmark) type_shape_size(count int) ! {
	library := 'pub struct Row { pub: value int }\n' +
		'pub fn maybe() ?Row {}\npub fn fetch() ![]Row {}'
	header := 'import lib as api\nfn f(pointer &api.Row, rows []api.Row, ' +
		'fixed [3]api.Row, mapped map[string]api.Row) {\n'
	forms := {
		'dereference': '(*pointer).value'
		'array':       'rows[0].value'
		'fixed':       'fixed[0].value'
		'map':         "mapped['k'].value"
		'option':      'api.maybe()?.value'
		'result':      'api.fetch()![0].value'
	}
	for name, form in forms {
		content := header + (form + '\n').repeat(count) + '}'
		b.value_flow_case(content, library, '${name}/${count}')!
	}
}
