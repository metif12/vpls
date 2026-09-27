module analysis

import modules.text { Snapshot }

fn test_symbols_preserve_declaration_order_and_member_ownership() {
	source := 'module sample\n' +
		'const limit = 3\n' +
		'__global ( count int; C.status int )\n' +
		'struct Item { x, y int\n nested struct { value int } }\n' +
		'union Number { i int; f f64 }\n' +
		'enum State { ready; done }\n' +
		'interface Reader { read() int\n value int }\n' +
		'type Alias = Item\n' +
		'fn plain() { local := 1 }\n' +
		'fn (r Reader) read() int { return 0 }\n' +
		'fn (x Item) + (y Item) Item { return x }\n' +
		'fn C.puts(s &char) int\n'
	file := File.new(Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	symbols := file.symbols()
	expected := [
		Symbol{ name: 'limit', kind: .constant },
		Symbol{ name: 'count', kind: .global },
		Symbol{ name: 'C.status', kind: .global },
		Symbol{ name: 'Item', kind: .structure },
		Symbol{ name: 'x', kind: .field, parent: 3 },
		Symbol{ name: 'y', kind: .field, parent: 3 },
		Symbol{ name: 'nested', kind: .field, parent: 3 },
		Symbol{ name: 'value', kind: .field, parent: 6 },
		Symbol{ name: 'Number', kind: .union_type },
		Symbol{ name: 'i', kind: .field, parent: 8 },
		Symbol{ name: 'f', kind: .field, parent: 8 },
		Symbol{ name: 'State', kind: .enumeration },
		Symbol{ name: 'ready', kind: .enum_member, parent: 11 },
		Symbol{ name: 'done', kind: .enum_member, parent: 11 },
		Symbol{ name: 'Reader', kind: .interface_type },
		Symbol{ name: 'read', kind: .method, parent: 14 },
		Symbol{ name: 'value', kind: .field, parent: 14 },
		Symbol{ name: 'Alias', kind: .type_alias },
		Symbol{ name: 'plain', kind: .function },
		Symbol{ name: 'read', kind: .method },
		Symbol{ name: '+', kind: .method },
		Symbol{ name: 'C.puts', kind: .function },
	]
	assert symbols.map(it.name) == expected.map(it.name)
	assert symbols.map(it.kind) == expected.map(it.kind)
	assert symbols.map(it.parent) == expected.map(it.parent)
	for symbol in symbols {
		assert source[symbol.selection_start..symbol.selection_end] == symbol.name
		assert symbol.start <= symbol.selection_start
		assert symbol.selection_end <= symbol.end
	}
}

fn test_symbols_keep_comptime_branches_without_entering_function_bodies() {
	source := '\$if linux { struct A { x int } } \$else { type B = int }\n' +
		'struct Config { \$if debug { enabled bool } }\n' +
		'fn f() { type Hidden = int\n local := fn () {} }'
	file := File.new(Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	symbols := file.symbols()
	expected := ['A', 'x', 'B', 'Config', 'enabled', 'f']
	assert symbols.map(it.name) == expected
	assert symbols.map(it.parent) == [-1, 0, -1, -1, 3, -1]
}

fn test_symbol_names_ignore_trivia_and_recover_missing_parts() {
	source := '@[inline]\nfn C. /* gap */ puts()\nfn next() {\n'
	file := File.new(Snapshot.new(source)!)!
	symbols := file.symbols()
	assert symbols.map(it.name) == ['C.puts', 'next']
	assert symbols[0].start == 0
	selected := source[symbols[0].selection_start..symbols[0].selection_end]
	assert selected == 'C. /* gap */ puts'
	assert file.symbols() == symbols
	missing := File.new(Snapshot.new('struct {}\nfn ()')!)!
	assert missing.symbols().len == 0
}

fn test_deep_anonymous_members_use_an_explicit_stack() {
	depth := 3000
	source := 'struct Root { ' + 'next struct { '.repeat(depth) +
		'value int' + ' }'.repeat(depth + 1)
	file := File.new(Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	symbols := file.symbols()
	assert symbols.len == depth + 2
	for index, symbol in symbols {
		assert symbol.parent == index - 1
	}
}
