module project

import os

@[noinit]
pub struct Search {
pub:
	root    string   @[required]
	sources string   @[required]
	roots   []string @[required]
}

pub fn Search.read(fs FileSystem, directory string,
	roots []string) !Search {
	entry := fs.canonical(directory)!
	mut current := entry
	mut entries := fs.entries(current)!
	for {
		current = Search.parent(current, entries) or { break }
		entries = fs.entries(current)!
	}
	found := entries.any(it.name == 'v.mod')
	root := if found { current } else { entry }
	source := if found {
		path := os.join_path_single(root, 'v.mod')
		manifest := Manifest.parse(fs.read(path)!)!
		os.join_path_single(root, manifest.base_url)
	} else {
		entry
	}
	sources := Search.directory(fs, source)!
	mut paths := []string{len: roots.len + 1}
	paths[0] = sources
	mut count := 1
	for root_path in roots {
		path := Search.directory(fs, root_path)!
		unique := path !in paths
		paths[count] = path
		count += int(unique)
	}
	paths.trim(count)
	return Search{root, sources, paths}
}

fn Search.parent(directory string, entries []Entry) ?string {
	if entries.any(it.name in ['v.mod', '.v.mod.stop']) {
		return none
	}
	parent := os.dir(directory)
	return if parent == directory { none } else { parent }
}

fn Search.directory(fs FileSystem, path string) !string {
	canonical := fs.canonical(os.norm_path(path))!
	if !fs.is_directory(canonical)! {
		return error('expected a directory: ${canonical}')
	}
	return canonical
}
