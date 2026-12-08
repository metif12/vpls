module project

import modules.sequence { SortedStrings }

struct DirectoryFiles[T] {
	key string
mut:
	files []T
}

struct FileSlot[T] {
	dir  &DirectoryFiles[T]
	slot int
}

pub struct SourceFiles[T] {
mut:
	files map[string]FileSlot[T]
	dirs  map[string]&DirectoryFiles[T]
	order SortedStrings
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
	key := uri.substr_unsafe(0, uri.last_index_u8(`/`) + 1)
	mut dir := f.dirs[key] or {
		group := &DirectoryFiles[T]{ key: key }
		f.dirs[key] = group
		f.order.clear()
		group
	}
	f.files[uri] = FileSlot[T]{dir, dir.files.len}
	dir.files << file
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
		f.dirs.delete(dir.key)
		f.order.clear()
	}
	return file
}

pub fn (mut f SourceFiles[T]) prune[S](scope S) []T {
	$if S is EntryScope {
		return f.evict(scope)
	}
	mut removed := []T{}
	for _, dir in f.dirs {
		for file in dir.files {
			if !scope.includes(file.uri) { removed << file }
		}
	}
	for file in removed { f.take(file.uri) or { continue } }
	return removed
}

fn (mut f SourceFiles[T]) evict(scope EntryScope) []T {
	mut removed := []T{}
	f.order.load_keys(f.dirs)
	for root, _ in scope.roots {
		for dir in f.order.prefixed(root + '/') {
			bucket := f.dirs[dir] or { continue }
			removed << bucket.files
			for file in bucket.files { f.files.delete(file.uri) }
			f.dirs.delete(dir)
		}
	}
	if f.order.len != f.dirs.len { f.order.clear() }
	for _, root in scope.roots {
		if file := f.take(root) { removed << file }
	}
	return removed
}
