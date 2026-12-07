module lsp

import modules.project { PathRenames, LocalPath }

pub struct FileOperations[T] {
	will_rename T @[json: 'willRename']
}

struct FilePattern {
	glob    string
	matches string
}

struct FileFilter {
	scheme  string = 'file'
	pattern FilePattern
}

struct FileRegistration {
	filters []FileFilter
}

type FileProviders = FileOperations[FileRegistration]

fn (c FileOperations[bool]) provider() ?FileProviders {
	if !c.will_rename { return none }
	source := FileFilter{ pattern: FilePattern{'**/*.v', 'file'} }
	folder := FileFilter{ pattern: FilePattern{'**', 'folder'} }
	return FileProviders{FileRegistration{[source, folder]}}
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
