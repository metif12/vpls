module main

import modules.testkit.semantic
import modules.analysis { Project, Source }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }

fn test_type_navigation_matches_fresh_build_and_retains_old_world() {
	mut store := &Store{}
	content := 'struct Old {}\nstruct New {}\n' +
		'fn f(input Old) { copy := input\nuse(copy) }'
	id := store.open('untitled:type-edit', 1, content)!
	mut registry := analysis.Files.new(store)
	view := store.view(id)!
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs, none)!
	point := content.last_index('copy')?
	old := before.type_definition(id, point)?
	changed := '// 中😀\n' + content.replace('input Old', 'input New')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	parsed := semantic.file(.file, current.text)!
	updated := registry.source(current)!
	modules := [Module[Source]{'app', [updated]}]
	after := Project.new(current.revision, modules, none)!
	offset := changed.last_index('copy')?
	warm := after.type_definition(id, offset)?
	assert warm.target.selection.start == changed.index('New {}')?
	mut fresh_registry := analysis.Files.new(store)
	fresh := fresh_registry.source(current)!
	cold_inputs := [Module[Source]{'app', [fresh]}]
	cold := Project.new(current.revision, cold_inputs, none)!
	result := cold.type_definition(id, offset)?
	assert result.target.selection == warm.target.selection
	assert result.source == warm.source
	assert before.type_definition(id, point)? == old
	assert old.target.selection.start == content.index('Old {}')?
}
