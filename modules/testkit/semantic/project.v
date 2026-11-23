module semantic

import net.urllib
import modules.hir { DefinitionLink }
import modules.analysis { File, Files, Project, Source }
import modules.parser { EntryPoint }
import modules.task { Control }
import modules.text { Snapshot }
import modules.lexer { Lexed }
import modules.vfs { FileId, Store }
import modules.project { CapturedFile, Membership, Module, Workspace }

pub struct ProjectModel {
pub:
	project &Project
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
		assert hover.signature().len > 0
		hover.documentation()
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
	mut start := 0
	mut end := local.items.len
	for start < end {
		middle := start + (end - start) / 2
		past := local.items[middle].range.start < link.source.start
		start = if past { middle + 1 } else { start }
		end = if past { end } else { middle }
	}
	assert start < local.items.len
	assert local.items[start].range == link.source
}

pub fn file(entry EntryPoint, snapshot &Snapshot, control Control) !File {
	mut store := &Store{}
	id := store.open('untitled:fixture', 1, snapshot.content)!
	mut files := Files.new(store)
	if token := control.token { files.cancel_with(token) }
	return files.parse(store.view(id)!, entry)
}

pub fn membership(mut store Store, groups ...[]Module[FileId]) !Membership {
	workspaces := groups.map(captured(store, it)!)
	return Membership.load(mut store, ...workspaces)
}

pub fn captured(store &Store, group []Module[FileId]) !Workspace {
	mut modules := []Module[&CapturedFile]{cap: group.len}
	for input in group {
		mut files := []&CapturedFile{cap: input.files.len}
		for id in input.files {
			uri := store.uri(id)!
			files << &CapturedFile{ uri: uri }
		}
		modules << Module[&CapturedFile]{input.path, files}
	}
	return Workspace{modules}
}

pub fn discover(input project.Discovery, roots ...string) !Workspace {
	mut uris := []string{}
	for root in roots {
		url := urllib.URL{ scheme: 'file', path: root + '/query.v' }
		uris << url.str()
	}
	return capture(input, uris)
}

pub fn capture(input project.Discovery, uris []string) !Workspace {
	mut modules := []Module[&CapturedFile]{}
	mut positions := map[string]int{}
	mut inputs := []Module[&CapturedFile]{}
	for workspace in input.discover(uris)! {
		inputs << workspace.modules
	}
	for item in inputs {
		name := item.path.identity()
		if slot := positions[name] {
			assert modules[slot] == item
			continue
		}
		positions[name] = modules.len
		modules << item
	}
	return Workspace{modules}
}
