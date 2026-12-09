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
	mut spans := [Span{start, end}]
	selection := Selection.within(snapshot, mut spans)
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
	end := start + input.len
	mut spans := [Span{start, end}]
	range := Selection.within(snapshot, mut spans)
	expected := source[..start] + output + source[end..]
	driver := FormatterFixture({
		source:   target
		expected: target
	})
	edits := range.format('untitled:lines', driver, Control{})!
	assert Replacements(edits).apply(source)! == expected
}

fn test_projection_resynchronizes_after_an_interpolated_string() {
	header := 'fn f(n int) {\n'
	first := " s:='n=\${n}'; x:=1\n"
	last := ' y:=2\n}\n'
	source := header + first + last
	formatted := "\ts := 'n=\${n}'\n\tx := 1\n"
	target := header + formatted + '\ty := 2\n}\n'
	wanted := header + formatted + last
	driver := FormatterFixture({
		source: target
		wanted: target
	})
	file := Snapshot.new(source)!
	mut spans := [Span{header.len, header.len + first.len}]
	selected := Selection.within(file, mut spans)
	edits := selected.format('untitled:interpolation', driver, Control{})!
	assert Replacements(edits).apply(source)! == wanted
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
	mut spans := [Span{start, start + 3}]
	selection := Selection.within(snapshot, mut spans)
	edits := selection.format('untitled:quotes', driver, Control{})!
	assert Replacements(edits).apply(source)! == expected
}

fn test_disjoint_rewrites_are_verified_together() {
	source := 'fn f() {\n\tprintln("a")\n\tprintln("b")\n\tprintln("c")\n}'
	target := source.replace('"', "'") + '\n'
	expected := target.replace("'b'", '"b"')
	driver := FormatterFixture({
		source:   target
		expected: target
	})
	snapshot := Snapshot.new(source)!
	start := source.index('"a"')?
	last := source.index('"c"')?
	mut spans := [
		Span{last, source.len},
		Span{start + 1, start + 3},
		Span{last, last},
		Span{start, start + 1},
	]
	selection := Selection.within(snapshot, mut spans)
	edits := selection.format('untitled:rewrites', driver, Control{})!
	assert Replacements(edits).apply(source)! == expected
}

fn test_failed_batch_verification_keeps_spacing_around_rejected_rewrites() {
	first := '\ta:=1 + "a"\n'
	gap := '\tb:=2 + "b"\n'
	last := '\tc:=3 + "c"\n'
	head := 'fn f() {\n'
	tail := '}\n'
	source := head + first + gap + last + tail
	target := source.replace(':=', ' := ').replace('"', "'")
	driver := FormatterFixture({
		source: target
	})
	snapshot := Snapshot.new(source)!
	end := head.len + first.len
	mut spans := [Span{head.len, end}, Span{end + gap.len, source.len}]
	selection := Selection.within(snapshot, mut spans)
	edits := selection.format('untitled:fallback', driver, Control{})!
	wanted := target.replace("'", '"').replace('b := 2', 'b:=2')
	assert Replacements(edits).apply(source)! == wanted
}

fn test_document_path_respects_local_opt_out_and_virtual_documents() {
	assert Document.path('file:///project/%5fvfmt_off/main.v') == none
	assert Document.path('FILE:///project/main_vfmt_off.v') == none
	assert Document.path('untitled:_vfmt_off')? == 'source.v'
	local := Document.path('file:///project/main%20test.v')?
	assert local.ends_with('main test.v')
}
