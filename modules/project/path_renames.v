module project

import os

type PathMapping = map[string]string

fn (paths PathMapping) project(path string) string {
	if paths.len == 0 { return path }
	mut root := path
	for root !in paths {
		end := root.last_index_u8(os.path_separator[0])
		if end <= 0 { return path }
		root = root.substr_unsafe(0, end)
	}
	dest := paths[root]
	if root.len == path.len { return dest }
	return dest + path.substr_unsafe(root.len, path.len)
}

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

pub struct PathRenames {
mut:
	forward PathMapping
	reverse PathMapping
}

pub fn (p &PathRenames) resolve[T](resolver PathResolver) !T {
	mut dirs := Parents{}
	mut result := T{}
	keep_identity := $if T is PathRenames { true } $else { false }
	for old, new in p.forward {
		if old == new && !keep_identity { continue }
		from := dirs.entry(old, resolver)!
		to := dirs.entry(new, resolver)!
		result.add(from, to)!
	}
	return result
}

pub fn (mut p PathRenames) add(old LocalPath, new LocalPath) ! {
	if old != new && SourceRoot(old).contains(new) {
		return error('cannot move a directory inside itself')
	}
	if old in p.forward && p.forward[old] != new {
		return error('conflicting rename for ${old}')
	}
	if new in p.reverse && p.reverse[new] != old {
		return error('conflicting rename to ${new}')
	}
	p.forward[old] = new
	p.reverse[new] = old
}

pub fn (p &PathRenames) affects_modules() bool {
	for old, new in p.forward {
		if old == new { continue }
		if os.dir(old) != os.dir(new) { return true }
		if !old.ends_with('.v') || !new.ends_with('.v') { return true }
	}
	return false
}

pub type RenameScope = map[string]bool

fn (mut scope RenameScope) add(old LocalPath, new LocalPath) ! {
	if old == new { return }
	scope[Directory.uri(old)!] = true
	scope[Directory.uri(new)!] = true
}

pub fn (scope RenameScope) includes(uri string) bool {
	mut end := uri.len
	for end > 0 {
		part := uri.substr_unsafe(0, end)
		if part in scope { return false }
		end = part.last_index_u8(`/`)
	}
	return true
}

struct ListingChanges {
mut:
	created bool
	removed map[string]bool
	added   []string
}

struct RenamedFiles {
	FileSystem
	paths PathRenames
mut:
	listings map[string]ListingChanges
}

fn (p PathRenames) preview(fs FileSystem) RenamedFiles {
	mut preview := RenamedFiles{ FileSystem: fs, paths: p }
	for from, to in p.forward {
		if from == to { continue }
		parent := p.forward.project(os.dir(from))
		preview.listings[parent].removed[os.file_name(from)] = true
		preview.attach(to)
	}
	return preview
}

fn (mut fs RenamedFiles) attach(path string) {
	mut entry := path
	for {
		dir := os.dir(entry)
		name := os.file_name(entry)
		fs.listings[dir].removed[name] = true
		fs.listings[dir].added << name
		if fs.listings[dir].created || entry == dir { return }
		origin := fs.paths.reverse.project(dir)
		if _ := fs.FileSystem.canonical(origin) { return }
		fs.listings[dir].created = true
		entry = dir
	}
}

fn (fs &RenamedFiles) original(path string) !string {
	old := fs.paths.reverse.project(path)
	if fs.paths.forward.project(old) == path { return old }
	return error_with_code('moved path: ${path}', os.error_code_noent)
}

fn (fs &RenamedFiles) canonical(path string) !string {
	if fs.listings[path].created { return path }
	old := fs.FileSystem.canonical(fs.original(path)!)!
	return fs.paths.forward.project(old)
}

fn (fs &RenamedFiles) kind(path string) !EntryKind {
	if fs.listings[path].created { return .directory }
	old := fs.original(path)!
	kind := fs.FileSystem.kind(old)!
	if !kind.has(.link) { return kind }
	target := fs.FileSystem.canonical(old) or { return .link }
	if fs.paths.forward.project(target) != target { return .link }
	if os.dir(old) != os.dir(path) { return .link }
	return kind
}

fn (fs &RenamedFiles) read(path string) !string {
	return fs.FileSystem.read(fs.original(path)!)
}

fn (fs &RenamedFiles) entries(dir string) ![]string {
	if fs.listings[dir].created { return fs.listings[dir].added }
	names := fs.FileSystem.entries(fs.original(dir)!)!
	delta := fs.listings[dir] or { return names }
	mut entries := names.filter(it !in delta.removed)
	entries << delta.added
	return entries
}
