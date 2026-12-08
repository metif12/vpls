module project

import os

pub struct EntryPaths {
pub:
	resolver PathResolver @[required]
mut:
	parents map[string]string
}

fn (mut paths EntryPaths) entry(path string) !LocalPath {
	dir := os.dir(path)
	parent := paths.parents[dir] or {
		resolved := paths.resolver.resolve_path(dir)!
		paths.parents[dir] = resolved
		resolved
	}
	if dir == parent { return LocalPath(path) }
	return LocalPath(os.join_path_single(parent, os.file_name(path)))
}

pub fn (mut paths EntryPaths) resolve_uri(uri string) !string {
	path := LocalPath.from_uri(uri)!
	return LocalPath.uri(paths.entry(path)!)
}

pub fn (mut paths EntryPaths) renamed(moves &PathRenames) ![]string {
	mut uris := []string{cap: moves.forward.len * 2}
	for old, new in moves.forward {
		if old == new { continue }
		from := paths.entry(old)!
		to := paths.entry(new)!
		if from == to { continue }
		uris << LocalPath.uri(from)!
		uris << LocalPath.uri(to)!
	}
	return uris
}
