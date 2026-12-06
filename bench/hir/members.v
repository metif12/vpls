module main

fn (b Benchmark) run_members(count int) ! {
	b.member_size(count)!
	b.object_size(count)!
}

fn (b Benchmark) object_size(count int) ! {
	forms := {
		'parameter': 'record.value'
		'local':     '{ item := api.Record{}\nitem.value }'
		'capture':   'call(fn [record] () { record.value })'
	}
	for label, statement in forms {
		content := 'import lib as api\nfn f(record api.Record) {\n' +
			(statement + '\n').repeat(count) + '}'
		b.member_case(content, 'value', '${label}/${count}')!
	}
}

fn (b Benchmark) member_size(count int) ! {
	forms := {
		'api.Color.red':                  'red'
		'api.Record{value: 1}':           'value'
		'__offsetof(api.Record, hidden)': 'hidden'
	}
	for statement, name in forms {
		content := 'import lib as api\nfn f() {\n' +
			(statement + '\n').repeat(count) + '}'
		b.member_case(content, name, '${name}/${count}')!
	}
}

fn (b Benchmark) member_case(content string, name string, label string) ! {
	library := 'pub enum Color { red }\n' +
		'pub struct Record { hidden int\npub:\nvalue int }'
	workspace := BodyWorkspace.new(content, library)!
	point := content.last_index(name) or { panic(name) }
	workspace.measure(b, point, 'member/${label}')
	construction := b.scaled(1000)
	workspace.build(construction, 'member/${label}')!
}
