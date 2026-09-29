module project

import net.urllib
import os

pub interface FileSystem {
	canonical(path string) !string
	files(directory string) ![]string
	read(path string) !string
}

pub struct Disk {}

pub fn (d Disk) canonical(path string) !string {
	if !os.exists(path) {
		return error('missing path: ${path}')
	}
	return os.real_path(path)
}

pub fn (d Disk) files(directory string) ![]string {
	entries := os.ls(directory)!
	mut files := []string{len: entries.len}
	mut count := 0
	for name in entries {
		path := os.join_path_single(directory, name)
		metadata := os.lstat(path)!
		kind := metadata.get_filetype()
		if kind !in [.regular, .symbolic_link] {
			continue
		}
		files[count] = name
		count++
	}
	files.trim(count)
	return files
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
	names := fs.files(root)!
	selected := config.select(names)
	mut files := []string{len: selected.len}
	for slot, name in selected {
		files[slot] = d.read_source(fs, root, name, mut contents)!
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
