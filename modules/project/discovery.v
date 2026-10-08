module project

import os
import modules.ast { ImportPath }
import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Element, Walk }

struct Discovery {
	fs     FileSystem  @[required]
	config BuildConfig @[required]
	search Search      @[required]
mut:
	pending   []string
	scheduled map[string]bool
	modules   []Module[string]
	contents  map[string]string
	listings  map[string]map[string]EntryKind
}

pub fn (search &Search) discover(fs FileSystem, config &BuildConfig,
	root string) !Workspace {
	mut discovery := Discovery{ fs: fs, config: *config, search: *search }
	discovery.schedule(fs.canonical(root)!)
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
		modules:  discovery.modules
		contents: discovery.contents
	}
}

fn (mut d Discovery) schedule(path string) {
	if path in d.scheduled { return }
	d.scheduled[path] = true
	d.pending << path
}

fn (mut d Discovery) collect(root string) ! {
	files := Directory.read(d.fs, d.config, root, mut d.contents)!
	mut imports := map[string]bool{}
	for uri in files {
		parsed := Parse.file(Lexed.new(d.contents[uri]))!
		Discovery.imports(parsed.tree.root(), mut imports)
	}
	mut paths := imports.keys()
	paths.sort()
	mut dependencies := []Dependency{cap: paths.len}
	for path in paths {
		location := d.resolve(root, path)!
		dependencies << Dependency{root, path, location}
		if location is Missing { continue }
		directory := location as Directory
		d.schedule(directory.path)
	}
	identity := ResolvedModule{root, dependencies}
	d.modules << Module[string]{identity, files}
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
	mut current := importer
	for {
		if current == d.search.root || current in d.search.roots { break }
		d.read_entries(current)!
		if '.v.mod.stop' in d.listings[current] { return missing_directory }
		parent := os.dir(current)
		if parent == current { break }
		current = parent
		found := d.find(current, path, parts)!
		if found is Directory { return found }
	}
	if parts[0] == os.file_name(d.search.root) {
		return d.find(d.search.root, path, parts[1..])
	}
	return missing_directory
}

fn (mut d Discovery) find(root string, path string, parts []string) !Location {
	mut current := root
	for part in parts {
		d.read_entries(current)!
		kind := d.listings[current][part] or { return missing_directory }
		if kind !in [.directory, .link] { return missing_directory }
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
	mut entries := map[string]EntryKind{}
	listing := d.fs.entries(path)!
	for entry in listing {
		entries[entry.name] = entry.kind
	}
	d.listings[path] = entries
}
