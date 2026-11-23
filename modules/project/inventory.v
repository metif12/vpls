module project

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
	mut files := []EntryPath{}
	for name in d.entries {
		if !config.accepts(name) { continue }
		entry := d.entry(name)!
		if entry.kind.has(.file) { files << entry }
	}
	return d.source_uris(config, mut files)
}

fn (d DirectoryListing) scan(config &BuildConfig, mut children []string) ![]string {
	mut files := []EntryPath{}
	for name in d.entries {
		source := config.accepts(name)
		visible := SourceRoot.visible(name)
		if !source && !visible { continue }
		entry := d.entry(name) or { continue }
		if source && entry.kind.has(.file) { files << entry }
		if !visible || !entry.kind.has(.directory) { continue }
		child := entry.resolve(d.fs) or { continue }
		children << child
	}
	return d.source_uris(config, mut files)
}

fn (d DirectoryListing) source_uris(config &BuildConfig, mut selected []EntryPath) ![]string {
	config.select_defaults(mut selected)
	if !selected.any(it.kind.has(.link)) {
		return selected.map(Directory.uri(it.path)!)
	}
	mut seen := map[string]bool{}
	mut uris := []string{cap: selected.len}
	for file in selected {
		path := file.resolve(d.fs) or { continue }
		if path in seen { continue }
		seen[path] = true
		uris << Directory.uri(path)!
	}
	return uris
}

struct SourceInventory {
mut:
	visited map[string]bool
	files   []string
}

fn (mut i SourceInventory) scan(root DirectoryListing, config &BuildConfig) ! {
	if root.path in i.visited { return }
	i.visited[root.path] = true
	mut pending := []string{}
	i.files << root.scan(config, mut pending)!
	for pending.len > 0 {
		path := pending.pop()
		if path in i.visited { continue }
		i.visited[path] = true
		listing := DirectoryListing.at(root.fs, path) or { continue }
		i.files << listing.scan(config, mut pending)!
	}
}
