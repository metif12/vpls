module main

import modules.analysis { Project, Source }
import modules.project { Module }
import modules.vfs { Store }

fn (b Benchmark) run_members() ! {
	for count in [10, 1000] {
		b.member_size(count)!
		b.object_size(count)!
	}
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
	mut store := &Store{}
	library := 'pub enum Color { red }\n' +
		'pub struct Record { hidden int\npub:\nvalue int }'
	lib := store.set_disk('file:///member-lib.v', library)!
	app := store.open('untitled:members', 1, content)!
	mut lr := analysis.Files.new(store)
	mut ar := analysis.Files.new(store)
	view := store.view(app)!
	dependency := store.view(lib)!

	imported := lr.source(dependency)!
	client := ar.source(view)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [imported]},
	]
	snapshot := Project.new(view.revision, inputs, none)!
	point := content.last_index(name) or { panic(name) }
	b.measure_body_name(snapshot, app, point, 'member/${label}')
	construction := b.scaled(1000)
	construction.build_body_names(store, view, imported, 'member/${label}')!
}
