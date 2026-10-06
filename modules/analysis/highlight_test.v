module analysis

import modules.hir { Registry, Span }
import modules.project { Module }
import modules.vfs { Store }

fn test_highlights_combine_lexical_and_resolved_symbol_roles() {
	content := '// docs\nstruct Base { value int }\nstruct Box { Base }\n' +
		'fn (b Base) read() int { return b.value }\n' +
		'const limit = 3\n__global total int\nenum Color { red }\n' +
		'type Alias = Base\ninterface Reader { read() int }\n' +
		'fn f[T](x Box, y T) { value := x.value\n' +
		'cb := fn [value] () { use(value) }\n' +
		'x.read()\nColor.red\nuse(limit)\nuse(total)\nx.Base\n' +
		'"hello \${y}"\nunknown() }'
	mut store := Store.new()
	id := store.open('untitled:tokens', 1, content)!
	view := store.view(id)!
	parsed := File.new(view.text)!
	mut registry := Registry.new(id)
	source := parsed.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	highlights := snapshot.highlights(id, parsed, Span{0, content.len})!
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
	assert snapshot.highlights(id, parsed, Span{8, 8})!.len == 0
	point := content.index('limit)')?
	selection := Span{point + 1, point + 2}
	assert snapshot.highlights(id, parsed, selection)! == [usage]
}

fn test_highlights_keep_operator_tokens_and_skip_ambiguous_names() {
	content := 'struct List {}\nfn (x List) [] (index int) int { return 0 }\n' +
		'const value = 1\nconst value = 2\nfn f() { use(value) }'
	mut store := Store.new()
	id := store.open('untitled:operators', 1, content)!
	view := store.view(id)!
	parsed := File.new(view.text)!
	mut registry := Registry.new(id)
	source := parsed.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	operator := content.index('[]')?
	highlights := snapshot.highlights(id, parsed, Span{operator, operator + 2})!
	assert highlights.len == 2
	assert highlights.all(it.kind == .method)
	assert highlights.all(it.modifiers.has(.declaration))
	assert highlights[0].range == Span{operator, operator + 1}
	assert highlights[1].range == Span{operator + 1, operator + 2}
	point := content.last_index('value')?
	assert snapshot.highlights(id, parsed, Span{point, point + 5})!.len == 0
}
