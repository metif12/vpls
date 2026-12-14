module project

import modules.task { Control }
import modules.sequence { SortedStrings }
import os
import net.urllib
import strings { equal_fold }

type SourceRoot = string

fn (root SourceRoot) contains(path string) bool {
	if !path.starts_with(root) { return false }
	if root.len == path.len { return true }
	if root.len > 0 && os.is_path_separator(root[root.len - 1]) { return true }
	return os.is_path_separator(path[root.len])
}

pub interface PathResolver {
	resolve_path(path string) !string
}

@[noinit]
pub struct WorkspaceRoot {
	prefix string
pub:
	path LocalPath
}

pub type LocalPath = string

pub fn LocalPath.uri(path string) !string {
	if !os.is_abs_path(path) || path.contains_u8(0) {
		return error('expected an absolute filesystem path')
	}
	$if windows {
		return error('Windows filesystem identities are not implemented')
	}
	if LocalPath.plain_path(path) { return 'file://' + path }
	url := urllib.URL{ path: path }
	return 'file://' + url.escaped_path()
}

fn LocalPath.plain_path(path string) bool {
	mut separator := false
	for byte in path {
		if separator && byte in [`/`, `.`] { return false }
		separator = byte == `/`
		if separator || byte.is_alnum() { continue }
		if byte !in [`-`, `_`, `.`, `~`] { return false }
	}
	return !separator || path.len == 1
}

pub fn (path LocalPath) affects_discovery(entry_changed bool) bool {
	if path.ends_with('.v') { return entry_changed }
	return os.file_name(path) in ['v.mod', '.v.mod.stop']
}

pub fn LocalPath.has_scheme(uri string) bool {
	scheme := 'file:'
	if uri.len < scheme.len { return false }
	return equal_fold(uri.substr_unsafe(0, scheme.len), scheme)
}

pub fn LocalPath.canonical(uri string, resolver PathResolver) !string {
	if !LocalPath.has_scheme(uri) { return uri }
	path := LocalPath.from_uri(uri)!
	return LocalPath.uri(resolver.resolve_path(path)!)
}

pub fn LocalPath.from_uri(uri string) !LocalPath {
	direct := $if windows { false } $else { uri.starts_with('file:///') }
	if direct && LocalPath.plain_path(uri.substr_unsafe(7, uri.len)) {
		return LocalPath(uri.substr_unsafe(7, uri.len))
	}
	url := urllib.parse(uri)!
	local := url.host == '' || equal_fold(url.host, 'localhost')
	user := url.user or { urllib.Userinfo{} }
	plain := url.raw_query == '' && url.fragment == '' && !url.force_query
	if user.username != '' || user.password_set {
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

pub fn (path LocalPath) workspace_root() !WorkspaceRoot {
	prefix := LocalPath.uri(path.trim_right('/') + '/')!
	return WorkspaceRoot{prefix, path}
}

fn (path LocalPath) parent() ?LocalPath {
	dir := os.dir(path)
	return if dir == path { none } else { LocalPath(dir) }
}

fn (path LocalPath) rebase(parent string, root string) LocalPath {
	if root == parent { return path }
	if parent == path { return LocalPath(root) }
	offset := if parent == '.' { 0 } else { parent.len }
	tail := path.substr_unsafe(offset, path.len)
	return LocalPath(os.join_path_single(root, tail))
}

fn (path LocalPath) importable_from(caller string) bool {
	mut dir := path
	for {
		parent := dir.parent() or { break }
		if SourceRoot(parent).contains(caller) { break }
		if os.file_name(dir) == 'internal' { return false }
		dir = parent
	}
	return true
}

pub type WorkspaceRoots = []WorkspaceRoot

pub fn (r WorkspaceRoots) includes(uri string) bool {
	return r.any(uri.starts_with(it.prefix))
}

pub fn (r WorkspaceRoots) update(add []string, remove []string) !FolderChange {
	mut selected := map[string]WorkspaceRoot{}
	for root in r { selected[root.path] = root }
	for uri in remove { selected.delete(string(LocalPath.from_uri(uri)!)) }
	for uri in add {
		path := LocalPath.from_uri(uri)!
		selected[path] = path.workspace_root()!
	}
	mut next := selected.values()
	next.sort(a.path < b.path)
	return FolderChange{r, WorkspaceRoots(next)}
}

pub struct FolderChange {
	before WorkspaceRoots
pub:
	after WorkspaceRoots
}

pub fn (change &FolderChange) includes(uri string) bool {
	if !uri.starts_with('file:') { return true }
	return change.before.includes(uri) && change.after.includes(uri)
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

enum DirectoryScope {
	imports
	workspace
}

enum ScanDepth {
	directory
	recursive
}

@[noinit]
pub struct DirectoryListing {
	path    string
	fs      FileSystem
	entries SortedStrings
}

pub fn DirectoryListing.read(fs FileSystem, path string) !DirectoryListing {
	return DirectoryListing.at(fs, fs.canonical(path)!)
}

fn DirectoryListing.at(fs FileSystem, canonical string) !DirectoryListing {
	mut entries := fs.entries(canonical)!
	entries.sort()
	return DirectoryListing{canonical, fs, entries}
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

fn (dir DirectoryListing) scan(relative string, scope DirectoryScope,
	mut pending []string) bool {
	mut source := false
	for name in dir.entries {
		source = source || name == 'v.mod' || name.ends_with('.v')
		if name.starts_with('.') { continue }
		if scope == .imports && !name.is_identifier() { continue }
		entry := dir.entry(name) or { continue }
		if entry.kind != .directory { continue }
		pending << os.join_path_single(relative, name)
	}
	return source
}

fn (dir DirectoryListing) expand(pattern string, mut matches []string,
	mut pending []string) ! {
	recursive := pattern == '**'
	if recursive { matches << dir.path }
	for name in dir.entries {
		if !recursive && !name.match_glob(pattern) { continue }
		entry := dir.entry(name)!
		if !entry.kind.has(.directory) { continue }
		path := entry.resolve(dir.fs)!
		if recursive { pending << path } else { matches << path }
	}
}

pub fn (d DirectoryListing) sources(config BuildConfig) ![]string {
	mut inventory := SourceInventory{ config: config }
	inventory.scan(d, .directory)!
	return inventory.sources()
}

type SourcePaths = map[string]bool

type SourceDirectories = map[string]DirectoryListing

struct SourceInventory {
	config   BuildConfig @[required]
	control  Control
	overlays map[string][]EntryPath
mut:
	pending []string
	visited SourceDirectories
	uris    []string
	linked  bool
}

fn (i &SourceInventory) sources() []string {
	if !i.linked { return i.uris }
	mut unique := SourcePaths{}
	for uri in i.uris { unique[uri] = true }
	return unique.keys()
}

fn (mut i SourceInventory) scan(root DirectoryListing, depth ScanDepth) ! {
	i.read(root, depth)!
	for i.pending.len > 0 {
		i.control.poll(0)!
		path := i.pending.pop()
		if path in i.visited { continue }
		dir := DirectoryListing.at(root.fs, path) or { continue }
		if dir.entries.includes('v.mod') { continue }
		i.read(dir, depth)!
	}
}

fn (mut i SourceInventory) read(dir DirectoryListing, depth ScanDepth) ! {
	i.visited[dir.path] = dir
	mut files := []EntryPath{}
	for slot, name in dir.entries {
		i.control.poll(slot)!
		descend := depth == .recursive && !name.starts_with('.')
		source := i.config.accepts(name)
		if !source && !descend { continue }
		entry := dir.entry(name) or {
			if depth == .directory { return err }
			continue
		}
		if source && entry.kind.has(.file) { files << entry }
		if !descend || !entry.kind.has(.directory) { continue }
		i.pending << entry.resolve(dir.fs) or { continue }
	}
	for entry in i.overlays[dir.path] {
		if dir.entries.includes(entry.name) { continue }
		files << entry
	}
	i.config.select_defaults(mut files)
	i.uris.ensure_cap(i.uris.len + files.len)
	for entry in files {
		path := entry.resolve(dir.fs) or { continue }
		i.uris << LocalPath.uri(path)!
		i.linked = i.linked || entry.kind.has(.link)
	}
}
