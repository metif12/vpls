module semantic

import modules.hir { DefinitionLink, Occurrence, SymbolId }
import modules.analysis { Files, Project, Source }
import modules.text { Edit }
import modules.lexer { Lexed }
import modules.sequence { partition_point }
import modules.vfs { FileId, Store }
import modules.project { Module, ModuleInputs }

pub struct ProjectModel {
pub:
	project &Project
}

pub fn ProjectModel.single(content string) !(&Project, FileId) {
	editor, snapshot := ProjectEditor.open(content, none)!
	return snapshot, editor.app
}

pub fn ProjectModel.same_binding(left SymbolId, right SymbolId) bool {
	if left.owner.file != right.owner.file { return false }
	same_owner := left.owner.ordinal == right.owner.ordinal
	return same_owner && left.kind == right.kind && left.slot == right.slot
}

pub fn ProjectModel.compare(warm ?DefinitionLink, cold ?DefinitionLink) {
	assert (warm == none) == (cold == none)
	left := warm or { return }
	right := cold or { panic('missing cold definition') }
	assert left.source == right.source
	assert left.target.range == right.target.range
	assert left.target.selection == right.target.selection
	a, b := left.target.symbol, right.target.symbol
	assert ProjectModel.same_binding(a, b)
}

pub fn (m ProjectModel) verify_fresh(cold &Project, file FileId,
	points []int) ? {
	for at in points {
		actual := m.project.definition(file, at)?
		expected := cold.definition(file, at)?
		ProjectModel.compare(actual, expected)
		assert actual.target.symbol.owner != expected.target.symbol.owner
	}
}

pub fn (m ProjectModel) verify_files(store &Store, ids []FileId) !int {
	snapshot := m.project
	mut links := 0
	for id in ids {
		source := snapshot.source(id) or { return error('missing source') }
		assert store.view(id)! == source.view
		links += m.verify(source)
	}
	return links
}

pub fn (m ProjectModel) verify(source Source) int {
	view := source.view
	id := view.id
	tokens := Lexed.new(view.text.content)
	mut links := 0
	for slot in 0 .. tokens.kinds.len {
		token := tokens.token(slot)
		link := m.project.definition(id, token.start) or { continue }
		assert link.source.start <= token.start
		assert link.source.end >= token.end
		target := m.project.source(link.target.symbol.owner.file) or {
			panic('missing definition source')
		}
		assert target.view.id == link.target.symbol.owner.file
		range := link.target.range
		assert range.start <= link.target.selection.start
		assert range.end >= link.target.selection.end
		target.range(range, .utf16) or { panic(err) }
		source.range(link.source, .utf16) or { panic(err) }
		target.range(link.target.selection, .utf16) or { panic(err) }
		m.reference(id, link)
		hover := m.project.hover(id, token.start) or {
			panic('missing hover at ${token.start}: ${tokens.source}')
		}
		assert hover.range == link.source
		assert hover.signature.len > 0
		links++
	}
	assert m.project.definition(id, -1) == none
	end := view.text.content.len
	assert m.project.definition(id, end) == none
	return links
}

fn (m ProjectModel) reference(file FileId, link DefinitionLink) {
	references := m.project.references(file, link.source.start)
	local := references.in_file(file)
	if local.items.len == 0 {
		source := m.project.source(file) or { panic('missing source') }
		content := source.view.text.content
		panic('missing references at ${link.source}: ${content}')
	}
	at := link.source.start
	before := fn (hit Occurrence, at int) bool { return hit.range.start < at }
	start := partition_point(local.items, at, before)
	assert start < local.items.len
	assert local.items[start].range == link.source
}

pub struct ProjectEditor {
	inputs ModuleInputs
	store  &Store
pub:
	app FileId
mut:
	files &Files
}

pub fn ProjectEditor.open(content string,
	library ?string) !(ProjectEditor, &Project) {
	mut store := &Store{}
	mut inputs := ModuleInputs{ cap: 1 + int(library != none) }
	if text := library {
		lib := store.set_disk('file:///lib.v', text)!
		inputs << Module[FileId]{'lib', [lib]}
	}
	app := store.open('untitled:fixture', 1, content)!
	inputs.prepend(Module[FileId]{'app', [app]})
	mut files := Files.new(store)
	initial := files.snapshot(inputs, none)!
	return ProjectEditor{inputs, store, app, files}, initial
}

pub fn (e &ProjectEditor) library() !FileId {
	return e.store.id('file:///lib.v') or { error('missing library') }
}

pub fn (mut e ProjectEditor) close() ! {
	e.store.close(e.store.uri(e.app)!)!
}

pub fn (mut e ProjectEditor) replace(id FileId, content string) !&Project {
	uri := e.store.uri(id)!
	if id == e.app {
		version := e.store.version(id)! + 1
		e.store.change(uri, version, [Edit{ text: content }], .utf16)!
	} else {
		e.store.set_disk(uri, content)!
	}
	return e.files.snapshot(e.inputs, none)
}
