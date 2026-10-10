module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.vfs { Store }

fn (b Benchmark) run_value_flows() ! {
	for count in [10, 1000] {
		b.value_flow_size(count)!
	}
}

fn (b Benchmark) value_flow_size(count int) ! {
	library := 'struct Leaf { pub: value int }\n' +
		'pub struct Branch { pub: child Leaf }\n' +
		'pub fn make() Branch { return Branch{} }'
	forms := {
		'copy':      '{ copy := input\ncopy.child.value }'
		'reference': '{ copy := &(api.Branch{})\ncopy.child.value }'
		'field':     'input.child.value'
		'call':      '{ copy := api.make()\ncopy.child.value }'
		'composite': '(api.make()).child.value'
	}
	header := 'import lib as api\nfn f(input api.Branch) {\n'
	for name, form in forms {
		content := header + (form + '\n').repeat(count) + '}'
		b.value_flow_case(content, library, '${name}/${count}')!
	}
}

fn (b Benchmark) value_flow_case(content string, library string,
	label string) ! {
	mut store := Store.new()
	lib := store.set_disk('file:///value-flow-lib.v', library)!
	app := store.open('untitled:value-flows', 1, content)!
	mut lr := Registry.new(lib)
	mut ar := Registry.new(app)
	view := store.view(app)!
	dependency := store.view(lib)!
	file := File.new(view.text)!
	imported := File.new(dependency.text)!.source(dependency, mut lr)!
	client := file.source(view, mut ar)!
	inputs := [
		Module[Source]{'app', [client]},
		Module[Source]{'lib', [imported]},
	]
	snapshot := Project.new(view.revision, inputs)!
	point := content.last_index('value') or { panic(label) }
	b.measure_body_name(snapshot, app, point, 'flow/${label}')
	construction := Benchmark{int_max(1, b.iterations / 1000)}
	construction.build_body_names(file, view, imported, 'flow/${label}')!
	construction.measure_body_build(file.syntax.tree, 'flow/${label}')!
}
