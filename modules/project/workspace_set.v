module project

import modules.vfs { Store }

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
	mut builder := MembershipBuilder{
		groups: []ModuleGroup{cap: w.workspaces.len}
	}
	for workspace in w.workspaces {
		builder.load(workspace, store)!
	}
	return Membership{builder.groups, builder.owners}
}
