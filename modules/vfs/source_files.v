module vfs

import modules.sequence { SortedStrings }

pub interface DirectoryFilter {
	select_dirs(order SortedStrings) []string
}

pub struct ChangedUris {
	files []string
pub:
	directories DirectoryFilter @[required]
}

type Subtrees = []string

pub fn ChangedUris.from(uris []string) ChangedUris {
	mut exact := map[string]string{}
	for uri in uris {
		prefix := if uri.ends_with('/') { uri } else { uri + '/' }
		if uris.len == 1 { return ChangedUris{[uri], Subtrees([prefix])} }
		if prefix != uri || prefix !in exact { exact[prefix] = uri }
	}
	mut prefixes := exact.keys()
	prefixes.sort()
	mut files := []string{cap: prefixes.len}
	for prefix in prefixes {
		n := files.len
		if n > 0 && prefix.starts_with(prefixes[n - 1]) { continue }
		prefixes[n] = prefix
		files << exact[prefix]
	}
	prefixes.trim(files.len)
	return ChangedUris{files, Subtrees(prefixes)}
}

fn (roots Subtrees) select_dirs(order SortedStrings) []string {
	if roots.len == 1 { return order.prefixed(roots[0]) }
	mut keys := []string{}
	for prefix in roots { keys << order.prefixed(prefix) }
	return keys
}

struct FileGroup[T] {
	key string
mut:
	files []T
}

struct FileSlot[T] {
	dir  &FileGroup[T]
	slot int
}

struct DirectoryIndex[T] {
mut:
	dirs  map[string]&FileGroup[T]
	order SortedStrings
}

fn (mut tree DirectoryIndex[T]) append(uri string, file T) FileSlot[T] {
	slash := uri.last_index_u8(`/`)
	end := if slash < 0 { uri.index_u8(`:`) } else { slash }
	key := uri.substr_unsafe(0, end + 1)
	mut dir := tree.dirs[key] or {
		group := &FileGroup[T]{ key: key }
		tree.dirs[key] = group
		tree.order.clear()
		group
	}
	slot := FileSlot[T]{dir, dir.files.len}
	dir.files << file
	return slot
}

fn (mut tree DirectoryIndex[T]) drain(scope DirectoryFilter) []&FileGroup[T] {
	tree.order.load_keys(tree.dirs)
	keys := scope.select_dirs(tree.order)
	mut removed := []&FileGroup[T]{cap: keys.len}
	for key in keys {
		dir := tree.dirs[key] or { continue }
		removed << dir
		tree.dirs.delete(key)
	}
	if removed.len > 0 { tree.order.clear() }
	return removed
}

pub struct SourceFiles[T] {
mut:
	directories DirectoryIndex[T]
	files       map[string]FileSlot[T]
}

pub fn (f &SourceFiles[T]) len() int {
	return f.files.len
}

pub fn (f &SourceFiles[T]) get(uri string) ?T {
	entry := f.files[uri] or { return none }
	return entry.dir.files[entry.slot]
}

pub fn (mut f SourceFiles[T]) put(file T) {
	uri := file.uri
	if entry := f.files[uri] {
		mut dir := entry.dir
		dir.files[entry.slot] = file
		return
	}
	f.files[uri] = f.directories.append(uri, file)
}

pub fn (mut f SourceFiles[T]) take(uri string) ?T {
	entry := f.files[uri] or { return none }
	f.files.delete(uri)
	mut dir := entry.dir
	file := dir.files[entry.slot]
	last := dir.files.pop()
	if entry.slot < dir.files.len {
		dir.files[entry.slot] = last
		f.files[last.uri] = entry
	}
	if dir.files.len == 0 {
		f.directories.dirs.delete(dir.key)
		f.directories.order.clear()
	}
	return file
}

pub fn (mut f SourceFiles[T]) prune[S](scope S) []T {
	if f.files.len == 0 { return [] }
	$if S is ChangedUris {
		dirs := f.directories.drain(scope.directories)
		mut removed := []T{}
		for dir in dirs { removed << dir.files }
		for file in removed { f.files.delete(file.uri) }
		for uri in scope.files {
			if file := f.take(uri) { removed << file }
		}
		return removed
	} $else {
		mut removed := []T{}
		for uri, entry in f.files {
			if scope.includes(uri) { continue }
			removed << entry.dir.files[entry.slot]
		}
		for file in removed { f.take(file.uri) or { continue } }
		return removed
	}
}
