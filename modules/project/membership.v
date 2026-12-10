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

pub fn (input &Workspace) graph() !WorkspaceGraph {
	mut files := map[string]WorkspaceFile{}
	for uri, file in input.files {
		files[uri] = WorkspaceFile{ imports: file.imports }
	}
	mut contexts := []ModuleGraph{cap: input.groups.len}
	for slot, group in input.groups {
		context := group.graph()!
		for uri, _ in context.owners {
			file := files[uri] or { WorkspaceFile{} }
			files[uri] = WorkspaceFile{file.imports, file.contexts + 1, slot}
		}
		contexts << context
	}
	mut local := input.local.clone()
	sort_unique(mut local)
	return WorkspaceGraph{input.selection, contexts, files, local}
}

fn (modules ModuleSet) require_sources(store &Store, disk &DiskChanges) ! {
	for group in modules {
		for uri in group.files {
			if uri in disk || store.loaded(uri) != none { continue }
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

@[noinit]
pub struct ModuleScope {
pub:
	root  FileId
	start int
	end   int
}

fn ModuleScope.claim(files []FileId, start int, end int,
	mut owners map[FileId]ModuleScope) {
	root := files[0] or { return }
	scope := ModuleScope{root, start, end}
	for id in files {
		if id !in owners { owners[id] = scope }
	}
}

@[noinit]
pub struct Membership {
	SourceSelection
pub:
	modules []Module[FileId]       @[required]
	owners  map[FileId]ModuleScope @[required]
}

pub const empty_membership = Membership{
	modules: []
	owners:  map[FileId]ModuleScope{}
}

pub fn (m &Membership) same_module(first FileId, second FileId) bool {
	if first == second {
		return true
	}
	left := m.owners[first] or { return false }
	right := m.owners[second] or { return false }
	return left.root == right.root
}

pub fn Membership.load(mut store Store, input &Workspace) !Membership {
	mut disk := DiskChanges{}
	for uri, file in input.files {
		if content := file.disk { disk[uri] = content }
	}
	for modules in input.groups { modules.require_sources(store, disk)! }
	store.update_disk(disk)!
	return Membership.from(input.groups.map(it.inputs(store)!), input.selection)
}

pub fn Membership.from(groups []ModuleInputs, selection SourceSelection) Membership {
	mut owners := map[FileId]ModuleScope{}
	mut modules := ModuleInputs{}
	for inputs in groups {
		start := modules.len
		end := start + inputs.len
		for input in inputs {
			ModuleScope.claim(input.files, start, end, mut owners)
		}
		if groups.len == 1 { return Membership{selection, inputs, owners} }
		modules << inputs
	}
	return Membership{selection, modules, owners}
}
