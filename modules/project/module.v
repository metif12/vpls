module project

import modules.vfs { FileId, Store }

pub struct Module[T] {
pub:
	path  ModulePath
	files []T
}

fn (m Module[T]) register(mut paths map[string]bool,
	mut files map[FileId]bool) ! {
	m.path.register(mut paths, true)!
	before := files.len
	for id in m.files {
		files[id] = true
	}
	if files.len - before != m.files.len {
		return error('a file may belong to only one module')
	}
}

fn (m Module[T]) registered(store &Store,
	mut files map[FileId]bool) !Module[FileId] {
	$if T !is string {
		$compile_error('expected module URI inputs')
	}
	mut ids := []FileId{len: m.files.len}
	for index, uri in m.files {
		id := store.id(uri) or { return error('workspace not installed') }
		ids[index] = id
		files[id] = true
	}
	return Module[FileId]{m.path, ids}
}
