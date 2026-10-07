module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { Store }

fn test_signature_keeps_old_snapshots_and_matches_fresh_analysis_after_edits() {
	mut store := Store.new()
	content := '// Original.\n' +
		'fn read[T](first T, second T) T { return first }\n' +
		'fn use() { read[int](1, 2) }'
	id := store.open('untitled:signature-edit', 1, content)!
	mut registry := Registry.new(id)
	view := store.view(id)!
	parsed := File.new(view.text)!
	source := parsed.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	before := Project.new(view.revision, inputs)!
	point := content.last_index('2)')?
	old := before.call(id, parsed, point)?.signature(parsed)!
	original_name := content.last_index('read')?
	identity := before.definition(id, original_name)?.target.symbol
	changed := content.replace('// Original.', '// Updated 中😀.\n// Second.')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	updated_file := File.new(current.text)!
	updated := updated_file.source(current, mut registry)!
	modules := [Module[Source]{'app', [updated]}]
	after := Project.new(current.revision, modules)!
	offset := changed.last_index('2)')?
	warm := after.call(id, updated_file, offset)?.signature(updated_file)!
	assert warm.documentation() == 'Updated 中😀.\nSecond.'
	assert warm.signature() == old.signature()
	assert warm.parameters == old.parameters
	assert warm.active == 1
	updated_name := changed.last_index('read')?
	new_identity := after.definition(id, updated_name)?.target.symbol
	assert identity == new_identity
	mut fresh_registry := Registry.new(id)
	fresh := updated_file.source(current, mut fresh_registry)!
	cold_inputs := [Module[Source]{'app', [fresh]}]
	cold := Project.new(current.revision, cold_inputs)!
	result := cold.call(id, updated_file, offset)?.signature(updated_file)!
	assert result.signature() == warm.signature()
	assert result.parameters == warm.parameters
	assert result.documentation() == warm.documentation()
	assert old.documentation() == 'Original.'
	assert before.call(id, parsed, point)?.signature(parsed)!.active == 1
	assert before.call(id, updated_file, point) == none
	assert after.call(id, parsed, offset) == none
}
