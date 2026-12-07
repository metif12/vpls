module formatting

import modules.hir { Span }
import modules.task { Control }
import modules.text { Replacements, Snapshot }

type FormatterFixture = map[string]string

fn (f FormatterFixture) format(input Document, control Control) !string {
	control.poll(0)!
	return f[input.content] or { return error('unexpected input') }
}

fn test_range_projection_keeps_layout_when_a_rewrite_crosses_the_cut() {
	source := 'module  main\nfn f(){\n x:="V"\n y:=2\n}'
	target := "module main\n\nfn f() {\n\tx := 'V'\n\ty := 2\n}\n"
	driver := FormatterFixture({
		source: target
	})
	snapshot := Snapshot.new(source)!
	start := source.index(' x')?
	end := source.index('V')?
	selection := Selection{Span{start, end}, snapshot}
	edits := selection.format('untitled:partial', driver, Control{})!
	expected := source.replace(' x:=', '\tx :=')
	assert Replacements(edits).apply(source)! == expected
}

fn test_range_projection_tracks_inserted_and_deleted_separators() {
	header := 'fn f(){\n'
	input := 'a:=1; b:=2\n'
	output := '\ta := 1\n\tb := 2\n'
	lines := 2048
	source := header + input.repeat(lines) + '}\n'
	target := 'fn f() {\n' + output.repeat(lines) + '}\n'
	snapshot := Snapshot.new(source)!
	start := header.len + (lines - 2) * input.len
	range := Selection{Span{start, start + input.len}, snapshot}
	expected := source[..start] + output + source[range.end..]
	driver := FormatterFixture({
		source:   target
		expected: target
	})
	edits := range.format('untitled:lines', driver, Control{})!
	assert Replacements(edits).apply(source)! == expected
}

fn test_contained_rewrite_with_only_spacing_changes_outside() {
	source := 'module   main\n\nfn f() {\n\tx := "v"\n}\n'
	expected := source.replace('"v"', "'v'")
	target := expected.replace('module   main', 'module main')
	driver := FormatterFixture({
		source: target
	})
	snapshot := Snapshot.new(source)!
	start := source.index('"v"')?
	selection := Selection{Span{start, start + 3}, snapshot}
	edits := selection.format('untitled:quotes', driver, Control{})!
	assert Replacements(edits).apply(source)! == expected
}

fn test_document_path_respects_local_opt_out_and_virtual_documents() {
	assert Document.path('file:///project/%5fvfmt_off/main.v') == none
	assert Document.path('FILE:///project/main_vfmt_off.v') == none
	assert Document.path('untitled:_vfmt_off')? == 'source.v'
	local := Document.path('file:///project/main%20test.v')?
	assert local.ends_with('main test.v')
}
