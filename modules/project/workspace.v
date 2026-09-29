module project

import modules.vfs { FileId, Store }

@[noinit]
pub struct Workspace {
	modules  []Module[string]  @[required]
	contents map[string]string @[required]
pub:
	dependencies []Dependency
}

pub fn Workspace.read(fs FileSystem, config &BuildConfig,
	directories []Directory) !Workspace {
	mut modules := []Module[string]{cap: directories.len}
	mut contents := map[string]string{}
	mut paths := map[string]bool{}
	mut roots := map[string]bool{}
	for directory in directories {
		root := directory.resolve(fs, mut paths, mut roots)!
		files := directory.read(fs, config, root, mut contents)!
		modules << Module[string]{directory.module_path, files}
	}
	return Workspace{ modules: modules, contents: contents }
}

pub fn (w &Workspace) install(mut store Store,
	previous ?Membership) !Membership {
	removed := if old := previous {
		old.removed_by(w, store)
	} else {
		[]string{}
	}
	store.update_disk(w.contents, removed)!
	mut modules := []Module[FileId]{cap: w.modules.len}
	mut owners := map[FileId]bool{}
	for input in w.modules {
		files := input.file_ids(store, mut owners)!
		modules << Module[FileId]{input.path, files}
	}
	return Membership{owners, modules}
}

fn (m Module[T]) file_ids(store &Store,
	mut owners map[FileId]bool) ![]FileId {
	mut files := []FileId{cap: m.files.len}
	for uri in m.files {
		id := store.id(uri) or { return error('workspace not installed') }
		files << id
		owners[id] = true
	}
	return files
}

fn (m &Membership) removed_by(current &Workspace, store &Store) []string {
	mut removed := []string{}
	for id, _ in m.owners {
		view := store.view(id) or { continue }
		if view.uri in current.contents {
			continue
		}
		removed << view.uri
	}
	return removed
}
