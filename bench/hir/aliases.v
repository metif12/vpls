module main

import strings

fn (b Benchmark) run_aliases() ! {
	for count in [10, 1000] {
		b.alias_size(count)!
		b.alias_depth(count)!
	}
}

fn (b Benchmark) alias_size(count int) ! {
	library := 'pub struct Row { pub: value int }\n' +
		'pub type Alias = Row\npub type Chain = Alias\n' +
		'pub enum Color { value }\npub type Paint = Color\n' +
		'pub interface Reader { read() Row }\npub type Source = Reader\n' +
		'pub type Ref = &Chain\npub type Rows = []Ref\n' +
		'pub type Maybe = ?Rows\npub fn maybe() Maybe {}\n' +
		'pub fn load() !Rows {}\n' +
		'pub fn (a Alias) get() Chain {}\npub fn Row.make() Row {}'
	header := 'import lib as api\n' +
		'fn f(x api.Chain, reader api.Source, r api.Ref) {\n'
	forms := {
		'alias_field':     'x.value'
		'alias_enum':      'api.Paint.value'
		'alias_interface': 'reader.read().value'
		'alias_reference': '(*r).value'
		'alias_container': 'api.load()![0].value'
		'alias_option':    'api.maybe()?[0].value'
		'alias_method':    'x.get().value'
		'alias_static':    'api.Chain.make().value'
	}
	for name, form in forms {
		content := header + (form + '\n').repeat(count) + '}'
		b.value_flow_case(content, library, '${name}/${count}')!
	}
}

fn (b Benchmark) alias_depth(count int) ! {
	mut library := strings.new_builder(count * 32)
	library.write_string('pub struct Row { pub: value int }\n')
	library.write_string('pub type Link0 = Row\n')
	for i in 1 .. count {
		library.write_string('pub type Link${i} = Link${i - 1}\n')
	}
	content := 'import lib as api\n' +
		'fn f(x api.Link${count - 1}) { x.value }'
	b.value_flow_case(content, library.str(), 'alias_depth/${count}')!
}
