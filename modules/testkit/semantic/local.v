module semantic

import modules.analysis { File, Project, Source, Completions }
import modules.hir { Span, SymbolId }
import modules.lexer { Identifier, Kind }
import modules.project { Module }
import modules.vfs { FileId, Store }
import strings

pub fn same_binding(left SymbolId, right SymbolId) bool {
	if left.owner.file != right.owner.file { return false }
	same_owner := left.owner.ordinal == right.owner.ordinal
	return same_owner && left.kind == right.kind && left.slot == right.slot
}

pub struct LocalModel {
pub:
	project &Project
	file    File
	id      FileId
}

pub fn LocalModel.new(content string) !LocalModel {
	mut store := &Store{}
	id := store.open('untitled:rename-model', 1, content)!
	view := store.view(id)!
	mut registry := analysis.Files.new(store)
	parsed := registry.parse(view, .file)!
	source := registry.source(view)!
	inputs := [Module[Source]{'app', [source]}]
	snapshot := Project.new(view.revision, inputs, none)!
	return LocalModel{snapshot, parsed, id}
}

pub fn (m &LocalModel) verify(ranges []Span, name Identifier) !string {
	content := m.file.text.content
	mut output := strings.new_builder(content.len)
	mut previous := 0
	for range in ranges {
		assert previous <= range.start
		assert range.start < range.end
		assert range.end <= content.len
		output.write_string(content[previous..range.start])
		output.write_string(name.text)
		previous = range.end
	}
	output.write_string(content[previous..])
	changed := output.str()
	after := LocalModel.new(changed)!
	assert after.file.syntax.lexical.len == 0, changed
	assert after.file.syntax.diagnostics.len == 0, changed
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
		identity := original.target.symbol
		assert same_binding(identity, renamed.target.symbol), changed
	}
	assert right.seek(.token) == none, changed
	return changed
}

pub fn (m &LocalModel) verify_completion(found Completions,
	expected map[string]int) ! {
	mut names := expected.keys()
	names.sort()
	assert found.candidates.len <= names.len
	assert found.incomplete == (found.candidates.len < names.len)
	content := m.file.text.content
	range := found.range
	for slot, name in names[..found.candidates.len] {
		assert found.candidates[slot].name == name, content
		label := if Kind.word(name).is_keyword() { '@${name}' } else { name }
		changed := content[..range.start] + label + content[range.end..]
		after := LocalModel.new(changed)!
		link := after.project.definition(after.id, range.start) or {
			return error('completion did not bind: ${changed}')
		}
		assert link.target.selection.start == expected[name], changed
	}
}
