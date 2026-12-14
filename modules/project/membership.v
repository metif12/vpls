module project

import os
import modules.sequence { sort_unique }
import modules.vfs { DiskChanges, FileId, Store }

pub struct Workspace {
pub:
	groups    []ModuleSet @[required]
	files     CapturedSources
	selection SourceSelection
	local     []string
}

pub fn (input &Workspace) graph() WorkspaceGraph {
	mut files := WorkspaceFiles{ cap: input.files.len }
	for uri, file in input.files {
		files[uri] = WorkspaceFile{ imports: file.imports }
	}
	mut owners := ModuleOwners{}
	for context, modules in input.groups {
		owners.index(modules, context, mut files)
	}
	for _, slots in owners {
		first := slots[0]
		group := input.groups[first.context][first.index]
		files.bind(group.files, slots)
	}
	mut local := input.local.clone()
	sort_unique(mut local)
	return WorkspaceGraph{
		SourceSelection: input.selection
		contexts:        input.groups
		files:           files
		local:           local
	}
}

type WorkspaceFiles = map[string]WorkspaceFile

fn (mut files WorkspaceFiles) bind(uris []string, slots []ModuleSlot) {
	for uri in uris {
		file := files[uri] or { WorkspaceFile{} }
		files[uri] = WorkspaceFile{file.imports, file.join(slots)}
	}
}

type ModuleOwners = map[string][]ModuleSlot

fn (mut owners ModuleOwners) index(modules ModuleSet, context int,
	mut files WorkspaceFiles) {
	for index, group in modules {
		slot := ModuleSlot{context, index}
		path := group.path
		if path is &ResolvedModule { owners[path.base] << slot }
		if path is string { files.bind(group.files, [slot]) }
	}
}

pub type ModuleInputs = []Module[vfs.FileId]

pub fn (inputs ModuleInputs) retain(mut files map[FileId]bool) {
	for group in inputs {
		for id in group.files { files[id] = true }
	}
}

@[noinit]
pub struct ModuleScope {
pub:
	root    FileId
	context int
}

type SourceOwners = map[vfs.FileId]ModuleScope

fn (mut owners SourceOwners) claim(files []FileId, context int) {
	root := files[0] or { return }
	scope := ModuleScope{root, context}
	for id in files {
		if id !in owners { owners[id] = scope }
	}
}

pub struct SourceSelection {
	config      ?BuildConfig
	directories SourceDirectories
}

pub fn (s &SourceSelection) admits(uri string, use WorkspaceScope) bool {
	local := use == .dependencies
	config := s.config or { return !local }
	path := LocalPath.from_uri(uri) or { return !local }
	if local && os.dir(path) !in s.directories { return false }
	return config.accepts(os.file_name(path))
}

pub fn (s &SourceSelection) tests(uri string, opened []string) ![]string {
	config := s.config or { return [] }
	path := LocalPath.from_uri(uri) or { return [] }
	if !config.accepts(os.file_name(path)) { return [] }
	dir := s.directories[os.dir(path)] or { return [] }
	mut tests := []string{}
	for name in dir.entries {
		if !config.test_file(name) { continue }
		entry := dir.entry(name)!
		if !entry.kind.has(.file) { continue }
		tests << LocalPath.uri(entry.resolve(dir.fs)!)!
	}
	for overlay in opened {
		if !config.test_file(overlay) { continue }
		target := LocalPath.from_uri(overlay) or { continue }
		if os.dir(target) == dir.path { tests << overlay }
	}
	sort_unique(mut tests)
	return tests
}

pub fn (s SourceSelection) membership(groups []ModuleInputs) Membership {
	mut owners := SourceOwners{}
	for context, modules in groups {
		for group in modules { owners.claim(group.files, context) }
	}
	return Membership{s, groups, owners}
}

pub const empty_membership = Membership{ groups: [], owners: {} }

@[noinit]
pub struct Membership {
	SourceSelection
pub:
	groups []ModuleInputs @[required]
	owners SourceOwners   @[required]
}

pub fn (m &Membership) same_module(first FileId, second FileId) bool {
	if first == second { return true }
	left := m.owners[first] or { return false }
	right := m.owners[second] or { return false }
	return left.root == right.root
}

pub fn Membership.load(mut store Store, input &Workspace) !Membership {
	mut disk := DiskChanges{}
	for uri, file in input.files {
		content := file.disk or { continue }
		known := store.disk(store.id(uri))
		if known != none && known.content == content { continue }
		disk[uri] = content
	}
	for modules in input.groups { modules.require_sources(store, disk)! }
	store.update_disk(disk)!
	return input.selection.membership(Builds(input.groups).inputs(store)!)
}
