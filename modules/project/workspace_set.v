module project

import modules.vfs { FileId, Store }

@[noinit]
pub struct WorkspaceSet {
	workspaces []Workspace       @[required]
	contents   map[string]string @[required]
}

pub fn WorkspaceSet.new(workspaces ...Workspace) !WorkspaceSet {
	owned := workspaces.clone()
	if workspaces.len == 1 {
		return WorkspaceSet{owned, workspaces[0].contents}
	}
	mut contents := map[string]string{}
	for workspace in workspaces {
		workspace.merge(mut contents)!
	}
	return WorkspaceSet{owned, contents}
}

pub fn (w &WorkspaceSet) install(mut store Store,
	previous Membership) !Membership {
	mut removed := []string{}
	for id, _ in previous.owners {
		view := store.view(id) or { continue }
		if view.uri in w.contents { continue }
		removed << view.uri
	}
	store.update_disk(w.contents, removed)!
	mut capacity := 0
	for workspace in w.workspaces {
		capacity += workspace.modules.len
	}
	mut builder := MembershipBuilder{
		modules: []Module[FileId]{cap: capacity}
	}
	for workspace in w.workspaces {
		builder.load(workspace, store)!
	}
	return Membership{builder.modules, builder.owners}
}
