module server

import modules.project { Workspace }

pub fn (mut s Session) install_workspace(loaded &Workspace) ! {
	previous := s.documents.semantics.workspace
	membership := loaded.install(mut s.documents.store, previous)!
	s.set_modules(membership)
	s.documents.semantics.workspace = s.documents.semantics.modules
}
