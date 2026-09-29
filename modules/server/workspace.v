module server

import modules.project { BuildConfig, Directory, FileSystem, Workspace }

pub fn (mut s Session) load_workspace(fs FileSystem, config &BuildConfig,
	directories []Directory) ! {
	loaded := Workspace.read(fs, config, directories)!
	previous := s.documents.semantics.workspace
	membership := loaded.install(mut s.documents.store, previous)!
	s.set_modules(membership)
	s.documents.semantics.workspace = s.documents.semantics.modules
}
