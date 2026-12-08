module project

import os

type Parents = map[string]string

fn (mut dirs Parents) entry(path string, r PathResolver) !LocalPath {
	dir := os.dir(path)
	parent := dirs[dir] or {
		resolved := r.resolve_path(dir)!
		dirs[dir] = resolved
		resolved
	}
	if dir == parent { return LocalPath(path) }
	return LocalPath(os.join_path_single(parent, os.file_name(path)))
}

pub struct EntryScope {
mut:
	roots map[string]string
}

pub fn EntryScope.from[T](files []T, resolver PathResolver) !EntryScope {
	mut parents := Parents{}
	mut scope := EntryScope{}
	for file in files {
		path := LocalPath.from_uri(file.uri)!
		entry := parents.entry(path, resolver)!
		scope.exclude(entry)!
	}
	return scope
}

fn (mut scope EntryScope) exclude(path LocalPath) ! {
	root := LocalPath.uri(path)!
	key := if root.ends_with('/') { root[..root.len - 1] } else { root }
	scope.roots[key] = root
}

fn (mut scope EntryScope) add(old LocalPath, new LocalPath) ! {
	if old == new { return }
	scope.exclude(old)!
	scope.exclude(new)!
}

pub fn (scope &EntryScope) includes(uri string) bool {
	if scope.roots.len == 1 {
		for _, uri_root in scope.roots {
			root := SourceRoot(uri_root)
			return !root.contains(uri)
		}
	}
	mut end := uri.len
	for end > 0 {
		part := uri.substr_unsafe(0, end)
		if part in scope.roots { return false }
		end = part.last_index_u8(`/`)
	}
	return true
}
