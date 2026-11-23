module main

import modules.testkit.semantic
import modules.analysis { Project, Source }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }

fn test_signature_keeps_old_snapshots_and_matches_fresh_analysis_after_edits() {
	mut store := &Store{}
	content := '// Original.\n' +
		'fn read[T](first T, second T) T { return first }\n' +
		'fn use() { read[int](1, 2) }'
	id := store.open('untitled:signature-edit', 1, content)!
	mut registry := analysis.Files.new(store)
	view := store.view(id)!
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs, none)!
	point := content.last_index('2)')?
	previous_call := source.call(point)?
	old := before.signature(previous_call)?
	original_name := content.last_index('read')?
	identity := before.definition(id, original_name)?.target.symbol
	changed := content.replace('// Original.', '// Updated 中😀.\n// Second.')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	updated_file := semantic.file(.file, current.text)!
	updated := registry.source(current)!
	modules := [Module[Source]{'app', [updated]}]
	after := Project.new(current.revision, modules, none)!
	offset := changed.last_index('2)')?
	current_call := updated.call(offset)?
	warm := after.signature(current_call)?
	assert warm.documentation() == 'Updated 中😀.\nSecond.'
	assert warm.signature() == old.signature()
	assert warm.parameters == old.parameters
	assert warm.active == 1
	updated_name := changed.last_index('read')?
	new_identity := after.definition(id, updated_name)?.target.symbol
	assert identity == new_identity
	mut fresh_registry := analysis.Files.new(store)
	fresh := fresh_registry.source(current)!
	cold_inputs := [Module[Source]{'app', [fresh]}]
	cold := Project.new(current.revision, cold_inputs, none)!
	result := cold.signature(current_call)?
	assert result.signature() == warm.signature()
	assert result.parameters == warm.parameters
	assert result.documentation() == warm.documentation()
	assert old.documentation() == 'Original.'
	assert before.signature(previous_call)?.active == 1
}
