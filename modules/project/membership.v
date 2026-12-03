module project

import modules.ast { ImportSummary }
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
	mut contexts := []ModuleGraph{cap: input.groups.len}
	for group in input.groups { contexts << group.graph()! }
	mut headers := map[string]&ImportSummary{}
	for uri, file in input.files { headers[uri] = file.imports }
	mut local := input.local.clone()
	sort_unique(mut local)
	return WorkspaceGraph{input.selection, contexts, headers, local}
}

fn (sources CapturedSources) merge(mut disk DiskChanges) ! {
	for uri, file in sources {
		content := file.disk or { continue }
		previous := disk[uri] or { content }
		if previous != content { return error('conflicting source: ${uri}') }
		disk[uri] = content
	}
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

pub fn (m &Membership) same_module(a FileId, b FileId) bool {
	if a == b {
		return true
	}
	left := m.owners[a] or { return false }
	right := m.owners[b] or { return false }
	return left.root == right.root
}

pub fn Membership.load(mut store Store, workspaces ...Workspace) !Membership {
	mut disk := DiskChanges{}
	mut contexts := []ModuleSet{}
	mut selection := SourceSelection{}
	for workspace in workspaces {
		workspace.files.merge(mut disk)!
		contexts << workspace.groups
	}
	for modules in contexts { modules.require_sources(store, disk)! }
	store.update_disk(disk)!
	if workspaces.len == 1 { selection = workspaces[0].selection }
	return Membership.from(contexts.map(it.inputs(store)!), selection)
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
