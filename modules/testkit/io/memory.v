module io

import modules.project { BuildConfig, DirectoryListing, EntryKind, LocalPath }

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

pub fn (m &Memory) entries(directory string) ![]string {
	if directory in m.failures {
		return error('unreadable directory: ${directory}')
	}
	names := m.directories[directory] or {
		return error('missing directory')
	}
	return names.clone()
}

pub fn (m &Memory) kind(path string) !EntryKind {
	target := m.aliases[path] or { path }
	mut kind := match true {
		target in m.directories { EntryKind.directory }
		else { EntryKind.file }
	}
	if path in m.aliases {
		kind |= .link
	}
	return kind
}

pub fn (m &Memory) read(path string) !string {
	if path in m.failures {
		return error('unreadable file: ${path}')
	}
	return m.contents[path] or { return error('missing file') }
}

pub fn Memory.selected(config &BuildConfig, names []string) ![]string {
	directories := { '/src': names }
	fs := Memory{ directories: directories }
	listing := DirectoryListing.read(fs, '/src')!
	files := listing.sources(config)!
	return files.map(LocalPath.from_uri(it)!.all_after_last('/'))
}
