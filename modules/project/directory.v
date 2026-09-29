module project

import net.urllib
import os

pub interface FileSystem {
	canonical(path string) !string
	entries(directory string) ![]Entry
	is_directory(path string) !bool
	read(path string) !string
}

pub enum EntryKind as u8 {
	file
	directory
	link
	other
}

pub struct Entry {
pub:
	name string
	kind EntryKind
}

pub struct Disk {}

pub fn (d Disk) canonical(path string) !string {
	if !os.exists(path) {
		return error('missing path: ${path}')
	}
	return os.real_path(path)
}

pub fn (d Disk) entries(directory string) ![]Entry {
	names := os.ls(directory)!
	mut entries := []Entry{len: names.len}
	for index, name in names {
		entries[index] = Entry.read(directory, name)!
	}
	return entries
}

fn Entry.read(directory string, name string) !Entry {
	path := os.join_path_single(directory, name)
	mut metadata := os.lstat(path)!
	if metadata.get_filetype() == .symbolic_link {
		metadata = os.stat(path) or { return Entry{name, .link} }
	}
	kind := match metadata.get_filetype() {
		.regular { EntryKind.file }
		.directory { .directory }
		else { .other }
	}
	return Entry{name, kind}
}

pub fn (d Disk) is_directory(path string) !bool {
	metadata := os.stat(path)!
	return metadata.get_filetype() == .directory
}

pub fn (d Disk) read(path string) !string {
	metadata := os.stat(path)!
	if metadata.get_filetype() != .regular {
		return error('expected a regular source file: ${path}')
	}
	return os.read_file(path)
}

pub struct Directory {
pub:
	module_path string @[required]
	path        string @[required]
}

fn (d Directory) resolve(fs FileSystem,
	mut paths map[string]bool, mut roots map[string]bool) !string {
	if d.path.len == 0 || d.path.contains_u8(0) {
		return error('empty or invalid directory path')
	}
	if !d.module_path.split('.').all(it.is_identifier()) {
		return error('invalid module path: ${d.module_path}')
	}
	root := fs.canonical(d.path)!
	if d.module_path in paths || root in roots {
		return error('module paths and directories must be unique')
	}
	paths[d.module_path] = true
	roots[root] = true
	return root
}

fn Directory.uri(path string) !string {
	if !os.is_abs_path(path) || path.contains_u8(0) {
		return error('expected an absolute filesystem path')
	}
	$if windows {
		return error('Windows filesystem identities are not implemented')
	}
	url := urllib.URL{ scheme: 'file', path: path }
	return url.str()
}

fn (d Directory) read(fs FileSystem, config &BuildConfig, root string,
	mut contents map[string]string) ![]string {
	entries := fs.entries(root)!
	mut names := []string{len: entries.len}
	mut count := 0
	for entry in entries {
		names[count] = entry.name
		count += int(entry.kind in [.file, .link])
	}
	names.trim(count)
	selected := config.select(names)
	mut files := []string{len: selected.len}
	for index, name in selected {
		files[index] = d.read_source(fs, root, name, mut contents)!
	}
	return files
}

fn (d Directory) read_source(fs FileSystem, root string, name string,
	mut contents map[string]string) !string {
	if name.contains_any('/\\') || name.contains_u8(0) {
		return error('invalid entry in ${d.module_path}: ${name}')
	}
	path := fs.canonical(os.join_path_single(root, name))!
	uri := Directory.uri(path)!
	if uri in contents {
		return error('duplicate source in ${d.module_path}: ${uri}')
	}
	contents[uri] = fs.read(path)!
	return uri
}
