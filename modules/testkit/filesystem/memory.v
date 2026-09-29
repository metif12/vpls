module filesystem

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

pub fn (m &Memory) files(directory string) ![]string {
	if directory in m.failures {
		return error('unreadable directory: ${directory}')
	}
	return m.directories[directory] or { return error('missing directory') }
}

pub fn (m &Memory) read(path string) !string {
	if path in m.failures {
		return error('unreadable file: ${path}')
	}
	return m.contents[path] or { return error('missing file') }
}
