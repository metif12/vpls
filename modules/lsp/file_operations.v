module lsp

import modules.project { LocalPath, PathRenames }

pub struct FileOperations[T] {
	will_rename T @[json: 'willRename']
	did_rename  T @[json: 'didRename']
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
const module_moves = FileRegistration{[v_sources, directories]}
const local_moves = FileRegistration{[FileFilter{}]}

fn (c FileOperations[bool]) provider() ?FileProviders {
	if !c.will_rename && !c.did_rename { return none }
	will := if c.will_rename { module_moves } else { none }
	did := if c.did_rename { local_moves } else { none }
	return FileProviders{will, did}
}

pub struct FileRename {
pub:
	old_uri string @[json: 'oldUri'; required]
	new_uri string @[json: 'newUri'; required]
}

pub struct RenameFilesParams {
pub:
	files []FileRename @[required]
}

pub fn (params RenameFilesParams) paths() !PathRenames {
	mut moves := PathRenames{}
	for file in params.files {
		old := LocalPath.from_uri(file.old_uri)!
		new := LocalPath.from_uri(file.new_uri)!
		moves.add(old, new)!
	}
	return moves
}
