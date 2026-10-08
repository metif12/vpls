module project

import os
import modules.ast { ImportPath }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Element, Walk }

pub enum Missing {
	directory
}

pub type Location = Directory | Missing

const missing_directory = Location(Missing.directory)

@[noinit]
pub struct Dependency {
pub:
	importer string   @[required]
	path     string   @[required]
	location Location @[required]
}

struct Discovery {
	fs     FileSystem  @[required]
	config BuildConfig @[required]
	search Search      @[required]
mut:
	pending      []Directory
	scheduled    map[string]Location
	paths        map[string]bool
	roots        map[string]bool
	modules      []Module[string]
	contents     map[string]string
	dependencies []Dependency
	listings     map[string]map[string]bool
}

pub fn Workspace.discover(fs FileSystem, config &BuildConfig,
	entry Directory, search &Search) !Workspace {
	mut discovery := Discovery{ fs: fs, config: *config, search: *search }
	canonical := Directory{entry.module_path, fs.canonical(entry.path)!}
	discovery.schedule(entry.module_path, canonical)!
	return discovery.finish()
}

fn (mut discovery Discovery) finish() !Workspace {
	mut cursor := 0
	for cursor < discovery.pending.len {
		directory := discovery.pending[cursor]
		discovery.collect(directory)!
		cursor++
	}
	return Workspace{
		modules:      discovery.modules
		contents:     discovery.contents
		dependencies: discovery.dependencies
	}
}

fn (mut d Discovery) schedule(path string, location Location) ! {
	if previous := d.scheduled[path] {
		if previous == location { return }
		return error('conflicting import: ${path}')
	}
	d.scheduled[path] = location
	if location is Directory {
		d.pending << Directory{location.module_path, location.path}
	}
}

fn (mut d Discovery) collect(directory Directory) ! {
	root := directory.resolve(d.fs, mut d.paths, mut d.roots)!
	files := directory.read(d.fs, d.config, root, mut d.contents)!
	owner := directory.module_path
	d.modules << Module[string]{owner, files}
	mut imports := map[string]bool{}
	for uri in files {
		parsed := Parse.file(Lexed.new(d.contents[uri]))!
		Discovery.imports(parsed.tree.root(), mut imports)
	}
	mut paths := imports.keys()
	paths.sort()
	for path in paths {
		location := d.resolve(root, path)!
		d.dependencies << Dependency{owner, path, location}
		d.schedule(path, location)!
	}
}

fn Discovery.imports(root Element, mut imports map[string]bool) {
	mut pending := [root.children()]
	for pending.len > 0 {
		mut children := pending.pop()
		node := children.next() or { continue }
		pending << children
		branch := Discovery.visit(node, mut imports) or { continue }
		pending << branch
	}
}

fn Discovery.visit(node Element, mut imports map[string]bool) ?Walk {
	match node.kind {
		.comptime_if, .comptime_block { return node.children() }
		.import_declaration {}
		else { return none }
	}
	spec := node.lookup(.import_spec)?
	path := ImportPath.read(spec)?
	imports[path.text] = true
	return none
}

fn (mut d Discovery) resolve(importer string, path string) !Location {
	parts := path.split('.')
	if !parts.all(it.is_identifier()) {
		return error('invalid import path: ${path}')
	}
	local := d.find(importer, path, parts)!
	resolved := local is Directory
	if resolved {
		return local
	}
	for root in d.search.roots {
		if root == importer { continue }
		found := d.find(root, path, parts)!
		available := found is Directory
		if available { return found }
	}
	return missing_directory
}

fn (mut d Discovery) find(root string, path string, parts []string) !Location {
	mut current := root
	for part in parts {
		d.read_entries(current)!
		_ := d.listings[current][part] or { return missing_directory }
		current = d.fs.canonical(os.join_path_single(current, part))!
	}
	return if d.fs.is_directory(current)! {
		Directory{path, current}
	} else {
		missing_directory
	}
}

fn (mut d Discovery) read_entries(path string) ! {
	if path in d.listings {
		return
	}
	mut entries := map[string]bool{}
	listing := d.fs.entries(path)!
	for entry in listing.filter(it.kind in [.directory, .link]) {
		entries[entry.name] = true
	}
	d.listings[path] = entries
}
