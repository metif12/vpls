module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }

fn test_type_navigation_matches_fresh_build_and_retains_old_world() {
	mut store := Store.new()
	content := 'struct Old {}\nstruct New {}\n' +
		'fn f(input Old) { copy := input\nuse(copy) }'
	id := store.open('untitled:type-edit', 1, content)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	file := File.new(view.text)!
	source := file.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs)!
	point := content.last_index('copy')?
	old := before.type_definition(id, point)?
	changed := '// 中😀\n' + content.replace('input Old', 'input New')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	parsed := File.new(current.text)!
	updated := parsed.source(current, mut registry)!
	modules := [Module[Source]{'app', [updated]}]
	after := Project.new(current.revision, modules)!
	offset := changed.last_index('copy')?
	warm := after.type_definition(id, offset)?
	assert warm.target.selection.start == changed.index('New {}')?
	mut fresh_registry := Registry.new(id)
	fresh := parsed.source(current, mut fresh_registry)!
	cold_inputs := [Module[Source]{'app', [fresh]}]
	cold := Project.new(current.revision, cold_inputs)!
	result := cold.type_definition(id, offset)?
	assert result.target.selection == warm.target.selection
	assert result.source == warm.source
	assert before.type_definition(id, point)? == old
	assert old.target.selection.start == content.index('Old {}')?
}
