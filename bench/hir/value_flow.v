module main

import modules.testkit.semantic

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
	workspace := BodyWorkspace.new(content, library)!
	point := content.last_index('value') or { panic(label) }
	workspace.measure(b, point, 'flow/${label}')
	construction := b.scaled(1000)
	workspace.build(construction, 'flow/${label}')!
	file := semantic.file(.file, workspace.view.text)!
	construction.measure_body_build(file.syntax.tree, 'flow/${label}')!
}
