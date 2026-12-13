module project

import modules.sequence { sort_unique }
import modules.vfs { DiskChanges, FileId, Store }

pub struct Workspace {
pub:
	groups    []ModuleSet @[required]
	files     CapturedSources
	selection SourceSelection
	local     []string
}

type WorkspaceFiles = map[string]WorkspaceFile

type ModuleOwners = map[string][]ModuleSlot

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
	return WorkspaceGraph{input.selection, input.groups, files, local}
}

fn (mut owners ModuleOwners) index(modules ModuleSet, context int,
	mut files WorkspaceFiles) {
	for index, group in modules {
		slot := ModuleSlot{context, index}
		path := group.path
		if path is &ResolvedModule { owners[path.base] << slot }
		if path is string { files.bind(group.files, [slot]) }
	}
}

fn (mut files WorkspaceFiles) bind(uris []string, slots []ModuleSlot) {
	for uri in uris {
		file := files[uri] or { WorkspaceFile{} }
		files[uri] = WorkspaceFile{file.imports, file.join(slots)}
	}
}

fn (file WorkspaceFile) join(slots []ModuleSlot) []ModuleSlot {
	if file.slots.len == 0 { return slots }
	mut owners := map[int]ModuleSlot{}
	for slot in file.slots { owners[slot.context] = slot }
	for slot in slots {
		prior := owners[slot.context]
		if slot.index >= prior.index { owners[slot.context] = slot }
	}
	mut merged := owners.values()
	merged.sort(a.context < b.context)
	return merged
}

fn (modules ModuleSet) require_sources(store &Store, disk &DiskChanges) ! {
	for group in modules {
		for uri in group.files {
			if uri in disk || store.find(uri, .loaded) != none { continue }
			return error('missing workspace source: ${uri}')
		}
	}
}

pub fn (modules ModuleSet) inputs(store &Store) !ModuleInputs {
	mut inputs := ModuleInputs{ cap: modules.len }
	for group in modules {
		ids := group.files.map(store.id(it) or {
			return error('missing workspace source: ${it}')
		})
		inputs << Module[FileId]{group.path, ids}
	}
	return inputs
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

@[noinit]
pub struct Membership {
	SourceSelection
pub:
	groups []ModuleInputs @[required]
	owners SourceOwners   @[required]
}

pub const empty_membership = Membership{ groups: [], owners: {} }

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
	return input.selection.membership(input.groups.map(it.inputs(store)!))
}

pub fn (s SourceSelection) membership(groups []ModuleInputs) Membership {
	mut owners := SourceOwners{}
	for context, modules in groups {
		for group in modules { owners.claim(group.files, context) }
	}
	return Membership{s, groups, owners}
}
