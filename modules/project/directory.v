module project

import os
import runtime

pub interface FileSystem {
	canonical(path string) !string
	entries(directory string) ![]string
	kind(path string) !EntryKind
	read(path string) !string
}

pub struct Directory {
pub:
	module_path string @[required]
	path        string @[required]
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
	os.stat(path) or {
		return error_with_code('${path}: ${err.msg()}', err.code())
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

fn Disk.regular(path string) !u64 {
	metadata := os.stat(path)!
	if metadata.get_filetype() != .regular {
		return error('expected a regular source file: ${path}')
	}
	return metadata.size
}

pub fn (d Disk) read(path string) !string {
	Disk.regular(path)!
	return os.read_file(path)
}

pub type ReadBuffer = []u8

pub fn (mut b ReadBuffer) read(path string) ![]u8 {
	size := Disk.regular(path)!
	if size >= u64(max_int) { return error('file too large: ${path}') }
	if size >= u64(b.len) { b = ReadBuffer{ len: int(size) + 1 } }
	mut file := os.open(path)!
	defer { file.close() }
	count := file.read(mut b) or {
		if err is os.Eof && size == 0 { return [] }
		return err
	}
	if u64(count) != size { return error('file changed: ${path}') }
	return b[..count]
}

pub const disk_workers = int_min(runtime.nr_jobs(), runtime.nr_cpus())

pub type DiskFiles = []string

pub fn (files DiskFiles) collect[T, R](reader R) ![][]T {
	count := int_min(disk_workers, files.len)
	mut jobs := []thread ![]T{cap: count}
	for start in 0 .. count {
		jobs << spawn reader.read_batch(files[start..])
	}
	return jobs.wait()
}
