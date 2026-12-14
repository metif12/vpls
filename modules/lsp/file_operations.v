module lsp

import modules.project { LocalPath, PathRenames }

pub struct FileOperations[T] {
	did_create  T @[json: 'didCreate']
	did_delete  T @[json: 'didDelete']
	will_rename T @[json: 'willRename']
	did_rename  T @[json: 'didRename']
}

fn (c FileOperations[bool]) provider() ?FileProviders {
	if c == FileOperations[bool]{} { return none }
	return FileProviders{
		did_create:  if c.did_create { entry_changes } else { none }
		did_delete:  if c.did_delete { entry_changes } else { none }
		will_rename: if c.will_rename { module_moves } else { none }
		did_rename:  if c.did_rename { local_entries } else { none }
	}
}

struct FilePattern {
	glob    string = '**'
	matches ?string
}

struct FileFilter {
	scheme  string = 'file'
	pattern FilePattern
}

struct FileRegistration {
	filters []FileFilter
}

type FileProviders = FileOperations[?FileRegistration]

const v_sources = FileFilter{ pattern: FilePattern{'**/*.v', 'file'} }
const directories = FileFilter{ pattern: FilePattern{ matches: 'folder' } }
const v_documents = FileFilter{
	pattern: FilePattern{ glob: '**/{*.v,*.vv,*.vsh,v.mod,.v.mod.stop}' }
}

const entry_changes = FileRegistration{[v_documents, directories]}
const module_moves = FileRegistration{[v_sources, directories]}
const local_entries = FileRegistration{[FileFilter{}]}

pub struct FileRename {
pub:
	old_uri string @[json: 'oldUri'; required]
	new_uri string @[json: 'newUri'; required]
}

pub struct FileOperationParams[T] {
pub:
	files []T @[required]
}

pub type EntryFilesParams = FileOperationParams[DocumentIdentifier]

pub type RenameFilesParams = FileOperationParams[FileRename]

pub fn (params RenameFilesParams) paths() !PathRenames {
	mut moves := PathRenames{}
	for file in params.files {
		old := LocalPath.from_uri(file.old_uri)!
		new := LocalPath.from_uri(file.new_uri)!
		moves.add(old, new)!
	}
	return moves
}
