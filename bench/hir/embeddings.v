module main

import strings

fn (b Benchmark) run_embeddings() ! {
	for count in [10, 1000] {
		b.embedding_size(count)!
		b.embedding_depth(count)!
		b.embedding_aliases(count)!
	}
}

fn (b Benchmark) embedding_size(count int) ! {
	library := 'pub struct Row { pub: value int }\n' +
		'pub fn (x Row) read() ![]Row {}\n' +
		'pub struct Left { &Row }\npub struct Right { Row }\n' +
		'pub struct Outer { Left\nRight }\npub type Alias = Outer\n' +
		'pub interface Reader { item Row\nread() ![]Row }\n' +
		'pub interface Extended { Reader }'
	header := 'import lib as api\n' +
		'fn f(x api.Outer, a api.Alias, r api.Extended) {\n'
	forms := {
		'embedded_field':     'x.value'
		'embedded_explicit':  'x.Left.Row.value'
		'embedded_construct': 'api.Outer{value: 1}'
		'embedded_method':    'x.read()![0].value'
		'embedded_alias':     'a.value'
		'embedded_interface': 'r.item.value'
		'embedded_bound':     'cb := x.read\nfn [cb] () { cb()![0].value }'
	}
	for name, form in forms {
		content := header + ('{ ' + form + ' }\n').repeat(count) + '}'
		b.value_flow_case(content, library, '${name}/${count}')!
	}
}

fn (b Benchmark) embedding_depth(count int) ! {
	mut library := strings.new_builder(count * 40)
	library.write_string('pub struct Row { pub: value int }\n')
	library.write_string('pub struct Node0 { Row }\n')
	for i in 1 .. count {
		library.write_string('pub struct Node${i} { Node${i - 1} }\n')
	}
	content := 'import lib as api\n' +
		'fn f(x api.Node${count - 1}) { x.value }'
	b.value_flow_case(content, library.str(), 'embedded_depth/${count}')!
}

fn (b Benchmark) embedding_aliases(count int) ! {
	mut library := strings.new_builder(count * 100)
	mut members := strings.new_builder(count * 16)
	library.write_string('pub struct Row { pub: value int }\n')
	for i in 0 .. count {
		library.write_string('pub struct Branch${i} { Row }\n')
		members.write_string('Branch${i}\n')
	}
	library.write_string('pub struct Hub { ${members.str()} }\n')
	mut aliases := strings.new_builder(count * 16)
	for i in 0 .. count {
		library.write_string('pub type Alias${i} = Hub\n')
		aliases.write_string('Alias${i}\n')
	}
	library.write_string('pub struct Outer { ${aliases.str()} }\n')
	content := 'import lib as api\nfn f(x api.Outer) { x.value }'
	b.value_flow_case(content, library.str(), 'embedded_alias_graph/${count}')!
}
