module semantic

import modules.analysis { File, Project, Source }
import modules.hir { Registry, Span }
import modules.lexer { Identifier }
import modules.project { Module }
import modules.resolve { Entries }
import modules.vfs { FileId, Store }
import strings

pub struct RenameModel {
pub:
	project &Project
	file    &File
	id      FileId
}

pub fn RenameModel.new(content string) !RenameModel {
	mut store := Store.new()
	file := store.open('untitled:rename-model', 1, content)!
	view := store.view(file)!
	parsed := File.new(view.text)!
	mut registry := Registry.new(file)
	source := parsed.source(view, mut registry)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs)!
	return RenameModel{snapshot, parsed, file}
}

pub fn (m &RenameModel) verify(ranges Entries[Span], name Identifier) !string {
	content := m.file.text.content
	mut output := strings.new_builder(content.len)
	mut previous := 0
	for range in ranges.iter() {
		assert previous <= range.start
		assert range.start < range.end
		assert range.end <= content.len
		output.write_string(content[previous..range.start])
		output.write_string(name.text)
		previous = range.end
	}
	output.write_string(content[previous..])
	changed := output.str()
	after := RenameModel.new(changed)!
	assert after.file.diagnostics().len == 0, changed
	mut left := m.file.syntax.tree.walk()
	mut right := after.file.syntax.tree.walk()
	for {
		old := left.seek(.token) or { break }
		new := right.seek(.token) or { return error('missing renamed token') }
		assert old.token == new.token, changed
		before := m.project.definition(m.id, old.start)
		current := after.project.definition(after.id, new.start)
		assert (before == none) == (current == none), changed
		original := before or { continue }
		renamed := current or { continue }
		assert original.target.symbol == renamed.target.symbol, changed
	}
	assert right.seek(.token) == none, changed
	return changed
}
