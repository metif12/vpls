module server

import modules.project { Workspace, WorkspaceSet }

pub fn (mut s Session) install_workspace(loaded ...Workspace) ! {
	captured := WorkspaceSet.new(...loaded)!
	previous := s.documents.semantics.workspace
	membership := captured.install(mut s.documents.store, previous)!
	s.set_modules(membership)
	s.documents.semantics.workspace = membership
}
