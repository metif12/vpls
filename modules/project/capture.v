module project

import os
import modules.lexer { Lexed }
import modules.parser { Parse }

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
		if discovery.seed(listing)! { continue }
		listing.descend(fs, mut pending)!
	}
	return discovery.finish()
}

fn (mut d Discovery) seed(listing DirectoryListing) !bool {
	files := d.config.select(listing.entries)
	if files.len == 0 { return false }
	entry := d.search.entry(d.fs, listing.path, files[0])!
	d.schedule(entry.module_path, entry)!
	return true
}

fn (s &Search) entry(fs FileSystem, path string, file string) !Directory {
	for root in s.roots {
		if !path.starts_with(root + os.path_separator) { continue }
		relative := path[root.len + 1..]
		name := relative.replace(os.path_separator, '.')
		return Directory{name, path}
	}
	text := fs.read(os.join_path_single(path, file))!
	parsed := Parse.file(Lexed.new(text))!
	header := parsed.tree.root().lookup(.module_declaration) or {
		return Directory{'main', path}
	}
	mut tokens := header.walk()
	tokens.token() or { return error('missing module keyword') }
	name := tokens.token() or { return error('missing module name') }
	return Directory{name.text(), path}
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
		if !entry.name.is_identifier() { continue }
		child := os.join_path_single(d.path, entry.name)
		pending << fs.canonical(child)!
	}
}
