module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry, Surface }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }

fn test_hover_documentation_edits_keep_semantic_facts_and_old_views() {
	mut store := Store.new()
	content := '// First.\nfn read[T](value T) T { return value }\n' +
		'fn use() { read[int](1) }'
	id := store.open('untitled:hover-edit', 1, content)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	original := File.new(view.text)!
	first := original.source(view, mut registry)!
	inputs := [Module[Source]{'app', [first]}]
	before := Project.new(view.revision, inputs)!
	point := content.last_index('read')?
	old := before.hover(id, point)?
	identity := before.definition(id, point)?.target.symbol
	surface := Surface.lower(original.syntax.tree)
	changed := content.replace('// First.', '// Updated 中😀.\n// Second line.')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	parsed := File.new(current.text)!
	updated := parsed.source(current, mut registry)!
	assert Surface.lower(parsed.syntax.tree).items == surface.items
	after := Project.new(current.revision, [Module[Source]{'app', [updated]}])!
	offset := changed.last_index('read')?
	assert after.definition(id, offset)?.target.symbol == identity
	documentation := 'Updated 中😀.\nSecond line.'
	assert after.hover(id, offset)?.documentation() == documentation
	assert after.hover(id, offset)?.signature() == old.signature()
	assert old.documentation() == 'First.'
	assert before.hover(id, point)?.range == old.range
	mut fresh_registry := Registry.new(id)
	fresh := parsed.source(current, mut fresh_registry)!
	cold := Project.new(current.revision, [Module[Source]{'app', [fresh]}])!
	cold_hover := cold.hover(id, offset)?
	warm_hover := after.hover(id, offset)?
	assert cold_hover.signature() == warm_hover.signature()
	assert cold_hover.documentation() == warm_hover.documentation()
}

fn test_hover_keeps_body_identity_when_declarations_move_and_new_ones_arrive() {
	first := 'fn first(x int) { use(x) }\n'
	second := 'fn second(y string) { use(y) }\n'
	mut store := Store.new()
	id := store.open('untitled:hover-order', 1, first + second)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	source := File.new(view.text)!.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs)!
	point := first.index('x)')?
	identity := before.definition(id, point)?.target.symbol
	content := second + 'fn added(z bool) { use(z) }\n' + first
	store.change(view.uri, 2, [Edit{ text: content }], .utf16)!
	current := store.view(id)!
	parsed := File.new(current.text)!
	updated := parsed.source(current, mut registry)!
	modules := [Module[Source]{'app', [updated]}]
	after := Project.new(current.revision, modules)!
	assert after.definition(id, content.index('x)')?)?.target.symbol == identity
	expected := {
		'x)': 'parameter x int'
		'y)': 'parameter y string'
		'z)': 'parameter z bool'
	}
	for query, signature in expected {
		hover := after.hover(id, content.index(query)?)?
		assert hover.signature() == signature
	}
	assert before.hover(id, point)?.signature() == 'parameter x int'
}
