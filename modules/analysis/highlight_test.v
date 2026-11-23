module analysis

import modules.testkit.tokens
import modules.testkit.semantic
import modules.hir { Span }
import modules.project { Module }
import modules.vfs { Store }
import modules.text { Edit }

fn test_highlights_combine_lexical_and_resolved_symbol_roles() {
	content := '// docs\nstruct Base { value int }\nstruct Box { Base }\n' +
		'fn (b Base) read() int { return b.value }\n' +
		'const limit = 3\n__global total int\nenum Color { red }\n' +
		'type Alias = Base\ninterface Reader { read() int }\n' +
		'fn f[T](x Box, y T) { value := x.value\n' +
		'cb := fn [value] () { use(value) }\n' +
		'x.read()\nColor.red\nuse(limit)\nuse(total)\nx.Base\n' +
		'"hello \${y}"\nunknown() }'
	mut store := &Store{}
	id := store.open('untitled:tokens', 1, content)!
	view := store.view(id)!
	mut registry := Files.new(store)
	parsed := registry.parse(view, .file)!
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	highlights := tokens.highlights(snapshot, id, Span{0, content.len})!
	expected := {
		'// docs':       HighlightKind.comment
		'struct':        .keyword
		'Base {':        .structure
		'Box {':         .structure
		'value int':     .property
		'read() int {':  .method
		'b.value':       .parameter
		'limit =':       .variable
		'total int':     .variable
		'Color {':       .enumeration
		'red }':         .enum_member
		'Alias =':       .type_name
		'Reader {':      .interface_type
		'T](x':          .type_parameter
		'x Box':         .parameter
		'T) {':          .type_parameter
		'value :=':      .variable
		'value) }':      .variable
		'read()\nColor': .method
		'red\nuse':      .enum_member
		'limit)':        .variable
		'total)':        .variable
		'Base\n"':       .property
		'hello':         .string_literal
		'3\n':           .number
	}
	mut by_start := map[int]Highlight{}
	mut end := 0
	for highlight in highlights {
		assert end <= highlight.range.start
		assert highlight.range.start < highlight.range.end
		end = highlight.range.end
		by_start[highlight.range.start] = highlight
	}
	for query, kind in expected {
		offset := content.index(query)?
		assert by_start[offset].kind == kind, query
	}
	constant := by_start[content.index('limit =')?]
	assert constant.modifiers.has(.declaration)
	assert constant.modifiers.has(.readonly)
	usage := by_start[content.index('limit)')?]
	assert !usage.modifiers.has(.declaration)
	assert usage.modifiers.has(.readonly)
	assert !by_start[content.index('total)')?].modifiers.has(.readonly)
	assert content.index('unknown')? !in by_start
	assert tokens.highlights(snapshot, id, Span{8, 8})!.len == 0
	point := content.index('limit)')?
	selection := Span{point + 1, point + 2}
	assert tokens.highlights(snapshot, id, selection)! == [usage]
}

fn test_highlights_keep_operator_tokens_and_skip_ambiguous_names() {
	content := 'struct List {}\nfn (x List) [] (index int) int { return 0 }\n' +
		'const value = 1\nconst value = 2\nfn f() { use(value) }'
	mut store := &Store{}
	id := store.open('untitled:operators', 1, content)!
	view := store.view(id)!
	mut registry := Files.new(store)
	parsed := registry.parse(view, .file)!
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	operator := content.index('[]')?
	highlights := tokens.highlights(snapshot, id, Span{operator, operator + 2})!
	assert highlights.len == 2
	assert highlights.all(it.kind == .method)
	assert highlights.all(it.modifiers.has(.declaration))
	assert highlights[0].range == Span{operator, operator + 1}
	assert highlights[1].range == Span{operator + 1, operator + 2}
	point := content.last_index('value')?
	assert tokens.highlights(snapshot, id, Span{point, point + 5})!.len == 0
}

fn test_highlights_own_complete_syntax_without_promoting_the_file_cache() {
	content := 'fn first(value int) int { return value }\n' +
		'fn second() { first(1) }'
	mut store := &Store{}
	id := store.open('untitled:promoted-syntax', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(view)!
	source := snapshot.source(id)?
	assert source.queries.syntax.entry == .declarations
	range := Span{0, content.len}
	assert tokens.highlights(snapshot, id, range)!.len > 0
	prepared := source.queries.cached(0)?.value.prepared?
	assert source.queries.parsed()?.entry == .file
	assert files.cached(id)?.entry == .declarations
	assert tokens.highlights(snapshot, id, range)!.len > 0
	again := source.queries.cached(0)?.value.prepared?
	assert voidptr(again) == voidptr(prepared)
	point := content.index('return value')? + 7
	assert snapshot.definition(id, point)?.target.selection.start == 9
}

fn test_complete_semantic_syntax_preserves_diagnostics_and_survives_promotion() {
	content := 'fn broken() { value := }\nfn next() { println(2) }'
	mut store := &Store{}
	id := store.open('untitled:shared-parse', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(view)!
	range := Span{0, content.len}
	expected := tokens.highlights(snapshot, id, range)!
	assert expected.len > 0
	source := snapshot.source(id)?
	prepared := source.queries.cached(0)?.value.prepared?
	complete := source.queries.parsed()?
	assert complete.entry == .file
	assert complete.diagnostics.len > 0
	promoted := files.parse(view, .file)!
	assert voidptr(promoted.syntax) == voidptr(complete)
	cold := semantic.file(.file, view.text)!
	assert promoted.syntax.diagnostics == cold.syntax.diagnostics
	assert promoted.syntax.lexical == cold.syntax.lexical
	assert voidptr(files.source(view)!.queries) == voidptr(source.queries)
	files.clear()
	assert tokens.highlights(snapshot, id, range)! == expected
	assert promoted.syntax.diagnostics == cold.syntax.diagnostics
	assert promoted.syntax.lexical == cold.syntax.lexical
}

fn test_file_parse_enrichment_reaches_existing_project_sources() {
	content := 'fn first(value int) int { return value }'
	mut store := &Store{}
	id := store.open('untitled:shared-input', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(view)!
	source := snapshot.source(id)?
	assert source.queries.syntax.entry == .declarations
	complete := files.parse(view, .file)!
	assert voidptr(source.queries.parsed()?) == voidptr(complete.syntax)
	range := Span{0, content.len}
	expected := tokens.highlights(snapshot, id, range)!
	prepared := source.queries.cached(0)?.value.prepared?
	assert prepared.region() == none
	assert voidptr(source.queries.parsed()?) == voidptr(complete.syntax)
	files.clear()
	assert source.queries.parsed() == none
	assert tokens.highlights(snapshot, id, range)! == expected
}

fn test_whole_single_function_queries_share_the_root_parse() {
	content := 'fn first(value int) int { return value }'
	mut store := &Store{}
	id := store.open('untitled:single-root', 1, content)!
	view := store.view(id)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut snapshot := projects.project(view)!
	point := content.index('return value')? + 7
	partial := snapshot.source(id)?.bind(Span{point, point}, snapshot.world)!
	assert partial.semantics.id != 0
	range := Span{0, content.len}
	assert tokens.highlights(snapshot, id, range)!.len > 0
	source := snapshot.source(id)?
	query := source.queries.cached(0)?
	assert query.value.id == 0
	prepared := query.value.prepared?
	assert prepared.region() == none
	assert source.queries.parsed()?.entry == .file
	full := files.parse(view, .file)!
	assert voidptr(full.syntax) == voidptr(source.queries.parsed()?)
}

fn test_whole_single_function_queries_preserve_semantics_across_trivia_edits() {
	content := 'fn first(value int)int{return value}'
	mut store := &Store{}
	uri := 'untitled:single-root-edit'
	id := store.open(uri, 1, content)!
	mut files := Files.new(store)
	mut projects := Projects.new(files)
	mut before := projects.project(store.view(id)!)!
	range := Span{0, content.len}
	tokens.highlights(before, id, range)!
	old := before.source(id)?.queries.cached(0)?.value.bound?
	body := old.semantics.bodies[0]
	header := content.replace(')int{', ') int /* header */ {')
	changed := '// leading\n' + header.replace('return ', 'return /* gap */ ')
	store.change(uri, 2, [Edit{ text: changed }], .utf16)!
	view := store.view(id)!
	mut after := projects.project(view)!
	updated := Span{0, changed.len}
	actual := tokens.highlights(after, id, updated)!
	bound := after.source(id)?.queries.cached(0)?.value.bound?
	assert bound.semantics.region() == none
	queried_body := bound.semantics.bodies[0]
	assert queried_body.locals == body.locals
	assert queried_body.references == body.references

	assert queried_body.types == body.types
	mut registry := Files.new(store)
	cold_file := registry.parse(view, .file)!
	cold_source := registry.source(view)!
	input := Module[Source]{uri, [cold_source]}
	cold := Project.new(view.revision, [input], none)!
	assert actual == tokens.highlights(cold, id, updated)!
	computed := cold.source(id)?.queries.cached(0)?.value.bound?
	assert bound.semantics.bodies[0].range == computed.semantics.bodies[0].range
	expected := computed.semantics.fragments[0].references
	references := bound.semantics.fragments[0].references
	assert references.sites == expected.sites
}

fn test_mutable_bindings_fields_and_writes_have_independent_modifiers() {
	content := 'module main\n__global total int\n' +
		'struct Box { mut: value int\n pub label int }\n' +
		'fn (mut box Box) fill(mut input int) { mut count := total\n' +
		'count++\nbox.value = count\ninput = box.label\n' +
		'cb := fn [count] () { read(count) }\nuse(mut input)\n' +
		'mut list := [count]\nlist[0] = input\n' +
		'for key, mut item in list { item = key } }'
	model := semantic.LocalModel.new(content)!
	range := Span{0, content.len}
	found := tokens.highlights(model.project, model.id, range)!
	mut by_start := map[int]HighlightModifiers{}
	for token in found {
		by_start[token.range.start] = token.modifiers
	}
	declared := HighlightModifiers.declaration
	mutable := HighlightModifiers.mutable
	write := mutable | .modification
	expected := {
		'total int':  declared | .global
		'total\n':    HighlightModifiers.global
		'value int':  declared | mutable
		'label int':  declared
		'count :=':   declared | mutable
		'count++':    write
		'box.value':  mutable
		'value =':    write
		'input =':    write
		'label\n':    HighlightModifiers.zero()
		'count) }':   HighlightModifiers.zero()
		'input)\n':   write
		'list[0]':    mutable
		'item = key': write
	}
	for site, flags in expected {
		pos := content.index(site)?
		assert pos in by_start, site
		assert by_start[pos] == flags, site
	}
}

fn test_highlights_match_full_syntax_across_outline_boundaries() {
	fields := '// 文档\nmodule main\nstruct Cell { mut: value int }\n' +
		'fn read(c Cell) int { return c.value }\n' +
		'fn write(mut c Cell) { c.value = read(c) }'
	conditional := '__global (\nx int\ny int\n)\n' +
		'$if linux { fn first() { mut n := y\nn++ } }\n' +
		'fn second() { use(x) }'
	variants := 'type State = Empty | Value(int)\nfn get(s State) {\n' +
		'match s { State.Value(n) { println(n) } else {} } }'
	sources := [
		fields,
		conditional,
		variants,
		'fn first() { mut x := }\nfn next() { println(2) }',
		'fn first(){ a := fn () int { return 1 }\nprintln(a()) }',
	]
	for content in sources {
		check_outline_highlights(content)!
	}
}

fn check_outline_highlights(content string) ! {
	mut store := &Store{}
	id := store.open('untitled:outline', 1, content)!
	view := store.view(id)!
	mut bounded := Files.new(store)
	bounded.budget(0)
	mut projects := Projects.new(bounded)
	actual := projects.project(view)!
	mut full := Files.new(store)
	full.parse(view, .file)!
	mut reference := Projects.new(full)
	expected := reference.project(view)!
	for range in [Span{0, content.len}, Span{3, content.len - 2}] {
		whole := tokens.highlights(expected, id, range)!
		assert whole.len > 0
		assert tokens.highlights(actual, id, range)! == whole
	}
}
