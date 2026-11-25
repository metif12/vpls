module project

import os
import modules.vfs { DiskChanges, FileId, Store }

pub struct Workspace {
pub:
	modules []Module[&CapturedFile] @[required]
}

type ModuleCatalog = map[string]Module[&CapturedFile]

pub fn Workspace.combine(groups []Workspace) !Workspace {
	mut modules := ModuleCatalog{}
	for group in groups { modules.include(group)! }
	return Workspace{modules.values()}
}

fn (mut c ModuleCatalog) include(group Workspace) ! {
	for input in group.modules {
		path := input.path.identity()
		previous := c[path] or { input }
		if previous != input { return error('conflicting module: ${path}') }
		c[path] = input
	}
}

pub fn Workspace.install(mut store Store, workspaces ...Workspace) ! {
	mut contents := DiskChanges{}
	for workspace in workspaces {
		for input in workspace.modules {
			Workspace.merge(input, mut contents)!
		}
	}
	store.update_disk(contents)!
}

fn Workspace.merge(input Module[&CapturedFile], mut contents DiskChanges) ! {
	for file in input.files {
		uri := file.uri
		content := file.disk or { continue }
		previous := contents[uri] or { content }
		if previous != content {
			return error('conflicting source: ${uri}')
		}
		contents[uri] = content
	}
}

pub fn (w &Workspace) inputs(store &Store) !ModuleInputs {
	mut modules := ModuleInputs{ cap: w.modules.len }
	for input in w.modules {
		ids := input.files.map(store.id(it.uri) or {
			return error('workspace not installed')
		})
		modules << Module[FileId]{input.path, ids}
	}
	return modules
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

pub fn (m &Membership) contains_uri(uri string) !bool {
	if !uri.starts_with('file:') {
		return false
	}
	directory := os.dir(LocalPath.from_uri(uri)!)
	return m.modules.any(it.path.identity() == directory)
}

pub fn Membership.load(mut store Store, workspaces ...Workspace) !Membership {
	Workspace.install(mut store, ...workspaces)!
	mut capacity := 0
	for workspace in workspaces {
		capacity += workspace.modules.len
	}
	mut modules := []Module[FileId]{cap: capacity}
	mut owners := map[FileId]ModuleScope{}
	for workspace in workspaces {
		start := modules.len
		end := start + workspace.modules.len
		for input in workspace.inputs(store)! {
			modules << input
			ModuleScope.claim(input.files, start, end, mut owners)
		}
	}
	return Membership{modules, owners}
}
