module main

import modules.testkit.semantic
import modules.analysis
import modules.project { Module }
import modules.text { Edit }
import modules.vfs { FileId, Store }

fn test_type_navigation_matches_fresh_build_and_retains_old_world() {
	mut store := &Store{}
	content := 'struct Old {}\nstruct New {}\n' +
		'fn f(input Old) { copy := input\nuse(copy) }'
	id := store.open('untitled:type-edit', 1, content)!
	mut files := analysis.Files.new(store)
	view := store.view(id)!
	source := files.source(view)!
	inputs := [Module[FileId]{'app', [id]}]
	before := files.snapshot(inputs, none)!
	point := content.last_index('copy')?
	old := before.type_definition(id, point)?
	changed := '// 中😀\n' + content.replace('input Old', 'input New')
	store.change(view.uri, 2, [Edit{ text: changed }], .utf16)!
	current := store.view(id)!
	parsed := semantic.file(.file, current.text)!
	after := files.snapshot(inputs, none)!
	offset := changed.last_index('copy')?
	warm := after.type_definition(id, offset)?
	assert warm.target.selection.start == changed.index('New {}')?
	mut fresh := analysis.Files.new(store)
	cold := fresh.snapshot(inputs, none)!
	result := cold.type_definition(id, offset)?
	assert result.target.selection == warm.target.selection
	assert result.source == warm.source
	assert before.type_definition(id, point)? == old
	assert old.target.selection.start == content.index('Old {}')?
}
