module project

import os

type PathMapping = map[string]string

fn (paths PathMapping) project(path string) string {
	if paths.len == 0 { return path }
	if dest := paths[path] { return dest }
	mut prefix := path
	for {
		last := prefix.last_index_u8(os.path_separator[0])
		if last <= 0 { break }
		prefix = prefix.substr_unsafe(0, last)
		if dest := paths[prefix] {
			return dest + path.substr_unsafe(last, path.len)
		}
	}
	return path
}

pub struct PathRenames {
mut:
	forward PathMapping
	reverse PathMapping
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

fn (requested PathRenames) preview(fs FileSystem) !RenamedFiles {
	mut p := PathRenames{}
	for old, new in requested.forward {
		from := LocalPath(old).resolved_from(os.dir(old), fs)!
		to := LocalPath(new).resolved_from(os.dir(new), fs)!
		p.add(from, to)!
	}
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
