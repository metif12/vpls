module project

import modules.task { Control }
import modules.sequence { partition_point }
import os
import net.urllib

@[noinit]
pub struct SourceRoot {
	prefix string
}

pub fn SourceRoot.new(uri string) !SourceRoot {
	canonical := LocalPath.from_uri(uri)!.canonical_uri()!
	return SourceRoot{canonical.trim_right('/') + '/'}
}

pub fn (r SourceRoot) contains(uri string) bool {
	if !uri.starts_with(r.prefix) {
		return false
	}
	end := uri.last_index_u8(`/`)
	if end < r.prefix.len {
		return true
	}
	return SourceRoot.visible(uri[r.prefix.len..end])
}

fn SourceRoot.visible(path string) bool {
	return !path.starts_with('.') && !path.contains('/.')
}

pub type LocalPath = string

pub fn (path LocalPath) is_manifest() bool {
	return os.file_name(path) in ['v.mod', '.v.mod.stop']
}

pub fn (path LocalPath) canonical_uri() !string {
	mut parent := string(path)
	mut suffix := []string{}
	for !os.exists(parent) {
		suffix << os.file_name(parent)
		next := os.dir(parent)
		if next == parent {
			return error('missing filesystem root')
		}
		parent = next
	}
	mut canonical := os.real_path(parent)
	for suffix.len > 0 {
		canonical = os.join_path_single(canonical, suffix.pop())
	}
	return Directory.uri(canonical)
}

pub fn LocalPath.from_uri(uri string) !LocalPath {
	direct := $if windows { false } $else { uri.starts_with('file:///') }
	if direct && Directory.plain_path(uri.substr_unsafe(7, uri.len)) {
		return LocalPath(uri[7..])
	}
	url := urllib.parse(uri)!
	local := url.host == '' || url.host == 'localhost'
	credentials := if user := url.user {
		user.username != '' || user.password_set
	} else {
		false
	}
	plain := url.raw_query == '' && url.fragment == '' && !url.force_query
	if credentials {
		return error('workspace URI cannot contain credentials')
	}
	if url.scheme != 'file' || !local || !plain {
		return error('expected a local file workspace URI: ${uri}')
	}
	if !os.is_abs_path(url.path) || url.path.contains_u8(0) {
		return error('expected an absolute workspace path: ${uri}')
	}
	return LocalPath(os.norm_path(url.path))
}

struct EntryPath {
	name string
	path string
	kind EntryKind
}

fn (p EntryPath) resolve(fs FileSystem) !string {
	if p.kind.has(.link) { return fs.canonical(p.path) }
	return p.path
}

fn (p EntryPath) stem() string {
	end := p.name.len - if p.name.ends_with('.c.v') { 4 } else { 2 }
	return p.name.substr_unsafe(0, end)
}

@[noinit]
pub struct DirectoryListing {
	path    string
	fs      FileSystem
	entries []string
}

pub fn DirectoryListing.read(fs FileSystem, path string) !DirectoryListing {
	return DirectoryListing.at(fs, fs.canonical(path)!)
}

fn DirectoryListing.at(fs FileSystem, canonical string) !DirectoryListing {
	mut entries := fs.entries(canonical)!
	entries.sort()
	return DirectoryListing{canonical, fs, entries}
}

fn (d DirectoryListing) contains(name string) bool {
	slot := partition_point(d.entries, name,
		fn (a string, b string) bool { return a < b })
	return slot < d.entries.len && d.entries[slot] == name
}

fn (d DirectoryListing) entry(name string) !EntryPath {
	if name.contains_any('/\\') || name.contains_u8(0) {
		return error('invalid entry in ${d.path}: ${name}')
	}
	sep := os.path_separator
	separator := if d.path.ends_with(sep) { '' } else { sep }
	path := '${d.path}${separator}${name}'
	kind := d.fs.kind(path) or {
		if !os.is_not_exist(err) { return err }
		EntryKind.other
	}
	return EntryPath{name, path, kind}
}

pub fn (d DirectoryListing) sources(config &BuildConfig) ![]string {
	mut inventory := SourceInventory{}
	inventory.collect(d, config, false)!
	return inventory.sources()
}

struct SourceInventory {
	bounded bool
	control Control
mut:
	visited map[string]bool
	uris    []string
	linked  bool
}

fn (i &SourceInventory) sources() []string {
	if !i.linked { return i.uris }
	mut unique := map[string]bool{}
	for uri in i.uris { unique[uri] = true }
	return unique.keys()
}

fn (mut i SourceInventory) collect(d DirectoryListing, config &BuildConfig,
	recursive bool) ![]string {
	i.visited[d.path] = true
	mut children := []string{}
	mut files := []EntryPath{}
	for name in d.entries {
		source := config.accepts(name)
		descend := recursive && SourceRoot.visible(name)
		if !source && !descend { continue }
		entry := d.entry(name) or {
			if !recursive { return err }
			continue
		}
		if source && entry.kind.has(.file) { files << entry }
		if !descend || !entry.kind.has(.directory) { continue }
		children << entry.resolve(d.fs) or { continue }
	}
	config.select_defaults(mut files)
	i.uris.ensure_cap(i.uris.len + files.len)
	for entry in files {
		path := entry.resolve(d.fs) or { continue }
		i.uris << Directory.uri(path)!
		i.linked = i.linked || entry.kind.has(.link)
	}
	return children
}

fn (mut i SourceInventory) scan(root DirectoryListing, config &BuildConfig,
	recursive bool) ! {
	if root.path in i.visited { return }
	mut pending := i.collect(root, config, recursive)!
	for pending.len > 0 {
		i.control.check()!
		path := pending.pop()
		if path in i.visited { continue }
		listing := DirectoryListing.at(root.fs, path) or { continue }
		if i.bounded && listing.contains('v.mod') { continue }
		pending << i.collect(listing, config, true)!
	}
}
