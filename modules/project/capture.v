module project

import os

pub fn (search &Search) capture(fs FileSystem, config &BuildConfig,
	root string) !Workspace {
	mut pending := [fs.canonical(root)!]
	mut seen := map[string]bool{}
	mut discovery := Discovery{ fs: fs, config: *config, search: *search }
	for pending.len > 0 {
		path := pending.pop()
		if path in seen { continue }
		seen[path] = true
		listing := DirectoryListing.read(fs, path)!
		files := config.select(listing.entries)
		if files.len > 0 { discovery.schedule(path) }
		listing.descend(fs, mut pending)!
	}
	return discovery.finish()
}

struct DirectoryListing {
	path    string
	entries []Entry
}

fn DirectoryListing.read(fs FileSystem, path string) !DirectoryListing {
	mut entries := fs.entries(path)!
	if entries.len > 1 { entries.sort(a.name < b.name) }
	return DirectoryListing{path, entries}
}

fn (d DirectoryListing) descend(fs FileSystem, mut pending []string) ! {
	for entry in d.entries {
		if entry.kind != .directory { continue }
		if entry.name.starts_with('.') { continue }
		child := os.join_path_single(d.path, entry.name)
		pending << fs.canonical(child)!
	}
}
