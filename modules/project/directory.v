module project

import net.urllib
import os

pub interface FileSystem {
	canonical(path string) !string
	entries(directory string) ![]string
	kind(path string) !EntryKind
	read(path string) !string
}

@[flag]
pub enum EntryKind as u8 {
	file
	directory
	link
	other
}

fn EntryKind.from_mode(kind os.FileType) EntryKind {
	return match kind {
		.regular { EntryKind.file }
		.directory { .directory }
		else { .other }
	}
}

pub struct Disk {}

pub fn (d Disk) canonical(path string) !string {
	if !os.exists(path) {
		if os.is_link(path) {
			return error('broken symbolic link: ${path}')
		}
		return error_with_code('missing path: ${path}', os.error_code_noent)
	}
	return os.real_path(path)
}

pub fn (d Disk) entries(directory string) ![]string {
	return os.ls(directory)
}

pub fn (d Disk) kind(path string) !EntryKind {
	metadata := os.lstat(path)!
	link := metadata.get_filetype() == .symbolic_link
	if !link { return EntryKind.from_mode(metadata.get_filetype()) }
	target := os.stat(path) or { return EntryKind.link }
	return EntryKind.from_mode(target.get_filetype()) | .link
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

fn Directory.uri(path string) !string {
	if !os.is_abs_path(path) || path.contains_u8(0) {
		return error('expected an absolute filesystem path')
	}
	$if windows {
		return error('Windows filesystem identities are not implemented')
	}
	if Directory.plain_path(path) { return 'file://' + path }
	url := urllib.URL{ path: path }
	return 'file://' + url.escaped_path()
}

fn Directory.plain_path(path string) bool {
	mut separator := false
	for byte in path {
		if byte == `/` && separator { return false }
		if byte == `.` && separator { return false }
		separator = byte == `/`
		if !separator && !byte.is_alnum() && byte !in [`-`, `_`, `.`, `~`] {
			return false
		}
	}
	return !separator || path.len == 1
}
