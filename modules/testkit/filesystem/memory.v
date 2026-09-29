module filesystem

import modules.project { Entry }
import os

pub struct Memory {
pub mut:
	directories map[string][]string
	contents    map[string]string
	aliases     map[string]string
	failures    map[string]bool
}

pub fn (m &Memory) canonical(path string) !string {
	if target := m.aliases[path] {
		return target
	}
	if path in m.directories || path in m.contents {
		return path
	}
	return error('missing path: ${path}')
}

pub fn (m &Memory) entries(directory string) ![]Entry {
	if directory in m.failures {
		return error('unreadable directory: ${directory}')
	}
	names := m.directories[directory] or {
		return error('missing directory')
	}
	return names.map(m.entry(directory, it))
}

fn (m &Memory) entry(directory string, name string) Entry {
	path := os.join_path_single(directory, name)
	target := m.aliases[path] or { path }
	return Entry{
		name: name
		kind: if target in m.directories { .directory } else { .file }
	}
}

pub fn (m &Memory) is_directory(path string) !bool {
	canonical := m.canonical(path)!
	return canonical in m.directories
}

pub fn (m &Memory) read(path string) !string {
	if path in m.failures {
		return error('unreadable file: ${path}')
	}
	return m.contents[path] or { return error('missing file') }
}
