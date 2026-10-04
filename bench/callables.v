module main

fn (b Benchmark) run_callables() ! {
	for count in [10, 1000] {
		b.callable_size(count)!
	}
}

fn (b Benchmark) callable_size(count int) ! {
	library := 'pub struct Row { pub: value int }\n' +
		'pub struct Store {}\n' +
		'pub interface Reader { item Row\nread() Row }\n' +
		'pub fn (s Store) read() Row {}\n' +
		'pub fn (s Store) load() ![]Row {}\n' +
		'pub fn Store.make() Store {}\npub fn make() Row {}'
	header := 'import lib as api\n' +
		'fn f(store api.Store, reader api.Reader) {\n'
	forms := {
		'method':           'store.read().value'
		'static':           'api.Store.make().read().value'
		'method_result':    'store.load()![0].value'
		'interface_field':  'reader.item.value'
		'interface_method': 'reader.read().value'
		'bound':            '{ cb := store.read\nfn [cb] () { cb().value } }'
		'function_value':   '{ cb := api.make\ncopy := cb\ncopy().value }'
	}
	for name, form in forms {
		content := header + (form + '\n').repeat(count) + '}'
		b.value_flow_case(content, library, '${name}/${count}')!
	}
}
