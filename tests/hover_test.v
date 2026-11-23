module main

import modules.testkit.semantic
import modules.analysis { Project, Source }
import modules.hir { Surface }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }

fn test_hover_documentation_edits_keep_semantic_facts_and_old_views() {
	mut store := &Store{}
	content := '// First.\nfn read[T](value T) T { return value }\n' +
		'fn use() { read[int](1) }'
	id := store.open('untitled:hover-edit', 1, content)!
	mut registry := analysis.Files.new(store)
	view := store.view(id)!
	original := semantic.file(.file, view.text)!
	first := registry.source(view)!
	inputs := [Module[Source]{'app', [first]}]
	before := Project.new(view.revision, inputs, none)!
	point := content.last_index('read')?
	old := before.hover(id, point)?
	identity := before.definition(id, point)?.target.symbol
	surface := Surface.lower(original.syntax.tree)
	changed := content.replace('// First.', '// Updated 中😀.\n// Second line.')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	parsed := semantic.file(.file, current.text)!
	updated := registry.source(current)!
	assert Surface.lower(parsed.syntax.tree).items == surface.items
	updated_module := Module[Source]{'app', [updated]}
	after := Project.new(current.revision, [updated_module], none)!
	offset := changed.last_index('read')?
	assert after.definition(id, offset)?.target.symbol == identity
	documentation := 'Updated 中😀.\nSecond line.'
	assert after.hover(id, offset)?.documentation() == documentation
	assert after.hover(id, offset)?.signature() == old.signature()
	assert old.documentation() == 'First.'
	assert before.hover(id, point)?.range == old.range
	mut fresh_registry := analysis.Files.new(store)
	fresh := fresh_registry.source(current)!
	fresh_module := Module[Source]{'app', [fresh]}
	cold := Project.new(current.revision, [fresh_module], none)!
	cold_hover := cold.hover(id, offset)?
	warm_hover := after.hover(id, offset)?
	assert cold_hover.signature() == warm_hover.signature()
	assert cold_hover.documentation() == warm_hover.documentation()
}

fn test_hover_rebinds_reordered_declarations_and_preserves_old_results() {
	first := 'fn first(x int) { use(x) }\n'
	second := 'fn second(y string) { use(y) }\n'
	mut store := &Store{}
	id := store.open('untitled:hover-order', 1, first + second)!
	mut registry := analysis.Files.new(store)
	view := store.view(id)!
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs, none)!
	point := first.index('x)')?
	identity := before.definition(id, point)?.target.symbol
	content := second + 'fn added(z bool) { use(z) }\n' + first
	store.change(view.uri, 2, [Edit{ text: content }], .utf16)!
	current := store.view(id)!
	updated := registry.source(current)!
	modules := [Module[Source]{'app', [updated]}]
	after := Project.new(current.revision, modules, none)!
	current_link := after.definition(id, content.index('x)')?)?
	assert current_link.target.symbol != identity
	assert before.definition(id, point)?.target.symbol == identity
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
