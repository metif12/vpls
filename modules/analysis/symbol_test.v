module analysis

import modules.task { Cancellation }
import modules.parser
import modules.testkit.semantic
import modules.text { Snapshot, Source }
import modules.vfs { Store }

fn read_outline(mut files Files, uri string, source text.Source) !Outline {
	mut output := SymbolRows{}
	input := files.outline(uri, source.indexed(), none)
	files.scan(input, mut output)!
	return Outline{ items: output }
}

fn test_outline_owner_reset_preserves_outputs_and_allows_new_workspace_reads() {
	store := &Store{}
	mut files := Files.new(store)
	first := Source.new('struct First { value int }')!
	before := read_outline(mut files, 'untitled:first', first)!.items
	files.budget(0)
	assert files.parsing.capacity() == 0
	gc_collect()
	assert before.map(it.name) == ['First', 'value']
	second := Source.new('fn second() {}')!
	after := read_outline(mut files, 'untitled:second', second)!.items
	files.budget(0)
	gc_collect()
	assert before.map(it.name) == ['First', 'value']
	assert after.map(it.name) == ['second']
}

fn test_symbol_outputs_keep_names_and_rows_independent() {
	snapshot := Snapshot.new('struct First { value int }')!
	first := semantic.file(.declarations, snapshot)!
	before := Outline.read(first.syntax.tree)!.items
	mut content := 'struct Box {}\nfn Box. /* gap */ new() Box {}\n'
	for index in 0 .. 256 {
		content += 'fn item${index}() {}\n'
	}
	second := semantic.file(.declarations, Snapshot.new(content)!)!
	expanded := Outline.read(second.syntax.tree)!.items
	after := Outline.read(first.syntax.tree)!.items
	assert expanded[1].name == 'Box.new'
	assert expanded.last().name == 'item255'
	assert before.map(it.name) == ['First', 'value']
	assert before == after
	assert before.data != after.data
}

fn test_symbols_and_semantics_share_declarations_with_exact_static_names() {
	mut store := &Store{}
	content := 'struct Box {}\nfn Box. /* owner */ new() Box {}\nfn main() {}'
	id := store.open('untitled:shared', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	entries := files.symbols(view, .entries)!
	assert entries.items.map(it.name) == ['main']
	rows := files.symbols(view, .full)!.items
	assert rows.map(it.name) == ['Box', 'Box.new', 'main']
	selected := rows[1]
	assert content[selected.selection.start..selected.selection.end] == 'new'
	memo := files.files[id] or { panic('missing file cache') }
	assert memo.value.queries == none
	source := files.source(view)!
	assert files.symbols(view, .full)!.items.data == rows.data
	assert voidptr(files.source(view)!.index()) == voidptr(source.index())
}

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
	file := semantic.file(.file, Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	symbols := Outline.read(file.syntax.tree)!.items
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
		selected := source[symbol.selection.start..symbol.selection.end]
		assert selected == symbol.name
		assert symbol.start <= symbol.selection.start
		assert symbol.selection.end <= symbol.end
	}
}

fn test_symbols_keep_comptime_branches_without_entering_function_bodies() {
	source := '\$if linux { struct A { x int } } \$else { type B = int }\n' +
		'struct Config { \$if debug { enabled bool } }\n' +
		'fn f() { type Hidden = int\n local := fn () {} }'
	file := semantic.file(.file, Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	symbols := Outline.read(file.syntax.tree)!.items
	expected := ['A', 'x', 'B', 'Config', 'enabled', 'f']
	assert symbols.map(it.name) == expected
	assert symbols.map(it.parent) == [-1, 0, -1, -1, 3, -1]
}

fn test_symbol_names_ignore_trivia_and_recover_missing_parts() {
	source := '@[inline]\nfn C. /* gap */ puts()\nfn next() {\n'
	file := semantic.file(.file, Snapshot.new(source)!)!
	symbols := Outline.read(file.syntax.tree)!.items
	assert symbols.map(it.name) == ['C.puts', 'next']
	assert symbols[0].start == 0
	selected := source[symbols[0].selection.start..symbols[0].selection.end]
	assert selected == 'C. /* gap */ puts'
	assert Outline.read(file.syntax.tree)!.items == symbols
	missing := semantic.file(.file, Snapshot.new('struct {}\nfn ()')!)!
	assert Outline.read(missing.syntax.tree)!.items.len == 0
}

fn test_symbol_range_ends_after_its_inline_comment() {
	mut store := &Store{}
	line := 'fn sample() {} // attached'
	uri := 'untitled:outline'
	id := store.open(uri, 1, line)!
	mut files := Files.new(store)
	before := files.symbols(store.view(id)!, .full)!
	edit := text.Edit{ text: line + '\n// next declaration\n' }
	store.change(uri, 2, [edit], .utf16)!
	after := files.symbols(store.view(id)!, .full)!
	assert after.items[0].end == line.len
	assert after.items == before.items
	assert after.revision == before.revision
}

fn test_symbol_coordinates_change_with_equal_byte_offsets() {
	uri := 'untitled:same-length'
	mut store := &Store{}
	id := store.open(uri, 1, '  fn sample() {}')!
	mut files := Files.new(store)
	before := files.symbols(store.view(id)!, .full)!
	edit := text.Edit{ text: '\n fn sample() {}' }
	store.change(uri, 2, [edit], .utf16)!
	after := files.symbols(store.view(id)!, .full)!
	assert after.items == before.items
	assert after.revision > before.revision
}

fn test_deep_anonymous_members_use_an_explicit_stack() {
	depth := 3000
	source := 'struct Root { ' + 'next struct { '.repeat(depth) +
		'value int' + ' }'.repeat(depth + 1)
	file := semantic.file(.file, Snapshot.new(source)!)!
	assert file.syntax.diagnostics.len == 0
	symbols := Outline.read(file.syntax.tree)!.items
	assert symbols.len == depth + 2
	for index, symbol in symbols {
		assert symbol.parent == index - 1
	}
}

fn test_declaration_parse_preserves_symbols_and_skips_body_syntax() {
	bodies := [
		'mut n := 0\n' + 'n += 1\n'.repeat(1000),
		'if true { nested := fn () { return }\n nested() }',
		"value := 'braces { } " + '\${call({1: 2})}' + "'",
		'type Hidden = int\nstruct Local { value int }',
		'/* } { */\n value := `}`',
		'if item.module { use() } else { other() }',
		'if true { nested := 1 } else { alternative := 2 }',
		'items := []int{} @[freed]',
	]
	for body in bodies {
		content := 'fn work() {\n' + body + '\n}\nstruct Tail { value int }'
		snapshot := Snapshot.new(content)!
		full := semantic.file(.file, snapshot)!
		outline := semantic.file(.declarations, snapshot)!
		assert full.syntax.diagnostics.len == 0, content
		symbols := Outline.read(outline.syntax.tree)!.items
		assert symbols == Outline.read(full.syntax.tree)!.items
		function := outline.syntax.tree.root().lookup(.function_declaration)?
		block := function.lookup(.block)?
		assert block.lookup(.local_declaration) == none
		assert block.lookup(.unparsed_body) != none, content
	}
}

fn test_declaration_parse_recovers_next_function_after_unclosed_body() {
	bodies := ['value := 1', '.@[}', 'item. @[broken]']
	expected := ['broken', 'next']
	for body in bodies {
		content := 'fn broken() { ${body}\nfn next() {}'
		snapshot := Snapshot.new(content)!
		full := semantic.file(.file, snapshot)!
		outline := semantic.file(.declarations, snapshot)!
		symbols := Outline.read(outline.syntax.tree)!.items
		assert symbols == Outline.read(full.syntax.tree)!.items, body
		assert symbols.map(it.name) == expected, body
	}
}

fn test_declaration_initializers_preserve_closure_signature_facts() {
	content := 'const callback = fn () int { return 42 }'
	snapshot := Snapshot.new(content)!
	full := semantic.file(.file, snapshot)!
	outline := semantic.file(.declarations, snapshot)!
	symbols := Outline.read(outline.syntax.tree)!.items
	assert symbols == Outline.read(full.syntax.tree)!.items
	assert (outline.syntax.tree).root().same_syntax((full.syntax.tree).root())
}

fn test_declaration_errors_do_not_expand_unrelated_bodies() {
	content := 'fn broken() { value := 1\nfn next() { local := 2 }'
	snapshot := Snapshot.new(content)!
	full := semantic.file(.file, snapshot)!
	outline := semantic.file(.declarations, snapshot)!
	symbols := Outline.read(outline.syntax.tree)!.items
	assert symbols == Outline.read(full.syntax.tree)!.items
	mut nodes := outline.syntax.tree.walk()
	assert nodes.seek(.unparsed_body)?.text() == 'local := 2 '
	assert outline.syntax.entry == .declarations
	assert outline.syntax.diagnostics.len > 0
}

fn test_semantic_query_does_not_compute_outline() {
	mut store := &Store{}
	id := store.open('untitled:lazy', 1, 'fn example() {}')!
	view := store.view(id)!
	mut files := Files.new(store)
	files.source(view)!
	memo := files.files[id] or { panic('missing file cache') }
	assert memo.value.outline == none
	assert files.symbols(view, .full)!.items.map(it.name) == ['example']
}

fn test_symbol_names_outlive_source_snapshots() {
	content := 'fn alpha() {}\nfn beta() {}\nfn gamma() {}'
	file := semantic.file(.declarations, Snapshot.new(content)!)!
	outline := Outline.read(file.syntax.tree)!.items
	before := outline
	start := uint(file.text.content.str)
	end := start + uint(file.text.content.len)
	for symbol in before {
		address := uint(symbol.name.str)
		assert address < start || address >= end
	}
	snapshot := Snapshot.new(content.replace('beta', 'renamed'))!
	mut revisions := parser.ParseBuffer{}
	reparsed := revisions.revise(file.syntax, snapshot.content)!
	after := Outline.read(reparsed.tree)!.items
	assert before.map(it.name) == ['alpha', 'beta', 'gamma']
	assert after.map(it.name) == ['alpha', 'renamed', 'gamma']
}

fn test_readonly_source_queries_do_not_publish_unaccounted_file_values() {
	mut store := &Store{}
	uri := 'file:///readonly.v'
	content := 'import os\nfn main() {}'
	id := store.set_disk(uri, content)!
	mut files := Files.new(store)
	view := store.view(id)!
	files.parse(view, .declarations)!
	files.trim()
	before := files.recency.cost
	memo := files.files[id] or { panic('missing file cache') }
	assert memo.value.outline == none
	assert memo.value.imports == none
	outline := read_outline(mut files, uri, view.text.Source)!.items
	imports := files.summary(id, content)?
	assert outline.map(it.name) == ['main']
	assert imports.paths.map(it.path) == ['os']
	assert memo.value.outline == none
	assert memo.value.imports == none

	assert files.recency.cost == before
}

fn test_outline_buffers_preserve_facts_across_reuse_and_cancellation() {
	mut files := Files.new(&Store{})
	uri := 'file:///transient.v'
	large := 'struct Large {\n' + 'field int\n'.repeat(1000) + '}'
	sources := ['fn first() {}', 'fn broken(', '"unterminated', large, '']
	mut retained := [][]Symbol{}
	for content in sources {
		snapshot := Snapshot.new(content)!
		retained << read_outline(mut files, uri, snapshot.Source)!.items
	}
	for slot, outline in retained {
		snapshot := Snapshot.new(sources[slot])!
		file := semantic.file(.declarations, snapshot)!
		fresh := Outline.read(file.syntax.tree)!.items
		assert outline == fresh
	}
	mut cancelled := &Cancellation{}
	cancelled.cancel()
	files.cancel_with(cancelled)
	original := Snapshot.new(sources[0])!
	if _ := read_outline(mut files, uri, original.Source) {
		assert false
	}
	files.cancel_with(&Cancellation{})
	recovered := read_outline(mut files, uri, original.Source)!.items
	assert recovered == retained[0]
	assert files.len() == 0
}

fn test_outline_revision_keeps_prefix_and_rebuilds_suffix_parent_ids() {
	source := 'struct Box { first int }\nfn keep() {}\nstruct Last { left int }'
	mut store := &Store{}
	id := store.open('untitled:outline', 1, source)!
	mut files := Files.new(store)
	old := files.symbols(store.view(id)!, .full)!
	changed := source + '\nstruct Next { right int }'
	store.change('untitled:outline', 2, [text.Edit{ text: changed }], .utf16)!
	updated := files.symbols(store.view(id)!, .full)!
	cold := parser.EntryPoint.declarations.source(changed)!
	assert updated.items == Outline.read(cold.tree)!.items
	assert old.items.last().name == 'left'
	assert updated.items[updated.items.last().parent].name == 'Next'
}

fn test_outline_reuses_and_relocates_nested_symbols_after_header_reads() {
	uri := 'untitled:edits'
	tail := 'struct Next { child struct { value int } }'
	before := 'module main\nfn main() { _ = 1 }\nfn keep() {}\n' + tail
	mut store := &Store{}
	id := store.open(uri, 1, before)!
	mut files := Files.new(store)
	old := files.symbols(store.view(id)!, .full)!
	sources := [
		before.replace('1', '2'),
		before.replace('1', '1000'),
		before.replace('fn main()', 'fn extra() {}\nfn main()'),
		before.replace('module main', 'module other'),
		before,
	]
	for slot, source in sources {
		edits := [text.Edit{ text: source }]
		store.change(uri, slot + 2, edits, .utf16)!
		view := store.view(id)!
		files.imports(view)!
		current := files.symbols(view, .full)!
		cold := parser.EntryPoint.declarations.source(source)!
		expected := Outline.read(cold.tree)!
		assert current.items == expected.items
		assert current.entries == expected.entries
		if slot == 0 {
			assert current.items.data == old.items.data
		}
	}
}

fn test_runnables_select_concrete_free_functions_from_declaration_headers() {
	content := [
		'module sample',
		'struct Box {}',
		'fn test_plain() {}',
		'pub fn test_result() ! {}',
		'fn test_option() ? {}',
		'fn test_void() void {}',
		'fn test_result_void() !void {}',
		'fn test_bad_option() ?void {}',
		'fn test_arg(x int) {}',
		'fn test_generic[T]() {}',
		'fn test_value() ?int { return none }',
		'fn (b Box) test_method() {}',
		'fn Box.test_static() {}',
		'fn C.test_foreign()',
		'fn testsuite_begin() {}',
		'$if linux { fn test_branch() {} }',
		'@[if flag ?]',
		'fn test_conditional() {}',
		'fn main() {}',
		'fn test_missing_body()',
	].join('\n')
	parsed := parser.EntryPoint.declarations.source(content)!
	outline := Outline.read(parsed.tree)!
	entries := outline.entries.map(outline.items[it])
	assert entries.all(it.role == .test)
	expected := [
		'test_plain',
		'test_result',
		'test_option',
		'test_void',
		'test_result_void',
	]
	assert entries.map(it.name) == expected
}
