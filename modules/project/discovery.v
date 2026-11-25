module project

import os
import strings
import v.vmod
import modules.ast { ImportSummary }
import modules.lexer { Lexed }
import modules.vfs { Store }
import modules.text { EditBuffer }
import modules.parser { Parse, ParseBuffer }
import modules.task { Control }

pub interface SourceCache {
	cached_imports(uri string, content string) ?&ImportSummary
}

pub struct SourceInputs {
pub:
	control  Control
	store    &Store = &Store{}
	overlays map[string]EditBuffer
	captured map[string]string
	cache    ?SourceCache
	parsing  &ParseBuffer = &ParseBuffer{}
}

pub fn (s &SourceInputs) content(uri string) ?string {
	if mut buffer := s.overlays[uri] { return buffer.snapshot().content }
	return s.disk(uri)
}

fn (s &SourceInputs) disk(uri string) ?string {
	if content := s.captured[uri] {
		return content
	}
	return s.store.disk(s.store.id(uri)?)?.content
}

@[heap]
struct Capture {
	Discovery
mut:
	sources  map[string]&CapturedFile
	opened   map[string][]string
	listings map[string]DirectoryListing
	layouts  map[string]ModuleLayout
	scopes   map[string]Search
	modules  map[string][]&CapturedFile
}

fn (mut c Capture) file(uri string, on_disk bool) !&CapturedFile {
	if known := c.sources[uri] {
		if !on_disk || known.disk != none { return known }
	}
	mut disk := ?string(none)
	if on_disk {
		disk = c.inputs.disk(uri) or { c.fs.read(LocalPath.from_uri(uri)!)! }
	}
	content := if mut buffer := c.inputs.overlays[uri] {
		buffer.snapshot().content
	} else {
		disk or { '' }
	}
	input := CapturedFile{ uri: uri, disk: disk }
	file := c.header(input, content)!
	c.sources[uri] = file
	return file
}

fn (mut c Capture) header(input CapturedFile, content string) !&CapturedFile {
	if cache := c.inputs.cache {
		if imports := cache.cached_imports(input.uri, content) {
			return &CapturedFile{ ...input, imports: imports }
		}
	}
	if !content.contains('import') { return &CapturedFile{ ...input } }
	mut buffer := c.inputs.parsing
	parsed := buffer.source(content, .declarations, c.inputs.control)!
	imports := ImportSummary.read(parsed.tree.root())
	return &CapturedFile{ ...input, syntax: parsed, imports: imports }
}

fn (mut c Capture) listing(path string) !DirectoryListing {
	if listing := c.listings[path] { return listing }
	canonical := c.fs.canonical(path)!
	listing := c.known(canonical)!
	if canonical != path { c.listings[path] = listing }
	return listing
}

fn (mut c Capture) known(path string) !DirectoryListing {
	if listing := c.listings[path] { return listing }
	listing := DirectoryListing.at(c.fs, path)!
	c.listings[path] = listing
	return listing
}

fn (mut c Capture) enclosing(dir DirectoryListing) !DirectoryListing {
	mut listing := dir
	for !listing.contains('v.mod') && !listing.contains('.v.mod.stop') {
		parent := os.dir(listing.path)
		if parent == listing.path { break }
		listing = c.known(parent)!
	}
	return listing
}

fn (mut c Capture) search(directory string) !Search {
	entry := c.listing(directory)!
	listing := c.enclosing(entry)!
	found := listing.contains('v.mod')
	root := if found { listing.path } else { entry.path }
	if search := c.scopes[root] { return search }
	layout := c.layout(listing)!
	sources := if found { layout.base } else { entry.path }
	mut paths := [sources]
	for root_path in c.roots {
		path := c.listing(os.norm_path(root_path))!.path
		if path !in paths { paths << path }
	}
	search := Search{root, paths, layout}
	c.scopes[root] = search
	return search
}

fn (mut c Capture) directory(layout ModuleLayout) ![]&CapturedFile {
	root := layout.base
	if cached := c.modules[root] { return cached }
	inventory := layout.inventory(c.known(root)!, c.config, c.inputs.control)!
	mut opened := map[string]bool{}
	for dir, _ in inventory.visited {
		for uri in c.opened[dir] { opened[uri] = true }
	}
	sources := inventory.sources()
	mut files := []&CapturedFile{cap: sources.len + opened.len}
	for uri in sources {
		c.inputs.control.check()!
		files << c.file(uri, true)!
		if opened.len > 0 { opened.delete(uri) }
	}
	for uri, _ in opened { files << c.file(uri, false)! }
	c.modules[root] = files
	return files
}

pub struct CapturedFile {
pub:
	uri     string @[required]
	disk    ?string
	syntax  ?&Parse
	imports &ImportSummary = ast.no_imports
}

struct Search {
	root   string   @[required]
	roots  []string @[required]
	layout ModuleLayout
}

fn (mut c Capture) layout(dir DirectoryListing) !ModuleLayout {
	if layout := c.layouts[dir.path] { return layout }
	if !dir.contains('v.mod') { return ModuleLayout{ base: dir.path } }
	path := os.join_path_single(dir.path, 'v.mod')
	content := c.inputs.disk(Directory.uri(path)!) or { c.fs.read(path)! }
	manifest := parse_manifest(content)!
	base := c.listing(manifest.source_root(dir.path))!.path
	mut subdirs := []string{}
	for name in manifest.unknown['subdirs'] {
		subdir := os.norm_path(os.join_path_single(base, name))
		kind := c.fs.kind(subdir) or { continue }
		if kind.has(.directory) { subdirs << c.fs.canonical(subdir)! }
	}
	layout := ModuleLayout{base, subdirs}
	c.layouts[dir.path] = layout
	return layout
}

fn (mut c Capture) import_layout(path string) !ModuleLayout {
	layout := c.layout(c.known(path)!)!
	if layout.base == path { return layout }
	owner := c.enclosing(c.known(layout.base)!)!
	return c.layout(owner)!.owner(layout.base)
}

fn parse_manifest(content string) !vmod.Manifest {
	input := Lexed.new(content)
	if input.diagnostics.len > 0 {
		return error('invalid manifest token')
	}
	mut source := strings.new_builder(content.len)
	mut previous_word := false
	for slot, kind in input.kinds {
		if kind.is_trivia() || kind == .eof { continue }
		word := kind.is_word() || kind == .number
		if word && previous_word { source.write_u8(` `) }
		previous_word = word
		token := input.token(slot)
		source.write_string(content.substr_unsafe(token.start, token.end))
	}
	if source.len == 0 { return vmod.Manifest{} }
	return vmod.decode(source.str())
}

pub struct Discovery {
pub:
	fs       FileSystem  @[required]
	config   BuildConfig @[required]
	roots    []string    @[required]
	inputs   SourceInputs
	implicit []Directory
}

pub fn (input Discovery) discover(uris []string) ![]Workspace {
	mut capture := &Capture{ Discovery: input }
	for uri, _ in input.inputs.overlays {
		input.inputs.control.check()!
		if !uri.starts_with('file:') { continue }
		path := LocalPath.from_uri(uri)!
		capture.opened[os.dir(path)] << uri
	}
	mut groups := map[string]&Loader{}
	mut virtual := []string{}
	mut seen := map[string]bool{}
	for uri in uris {
		input.inputs.control.check()!
		if !uri.starts_with('file:') {
			virtual << uri
			continue
		}
		directory := os.dir(LocalPath.from_uri(uri)!)
		path := capture.listing(directory)!.path
		if path in seen { continue }
		seen[path] = true
		search := capture.search(path)!
		mut group := groups[search.root] or {
			created := &Loader{ capture: capture, search: search }
			groups[search.root] = created
			created
		}
		group.schedule(search.layout.owner(path))
	}
	mut workspaces := []Workspace{cap: groups.len + virtual.len}
	for _, mut loader in groups {
		workspaces << Workspace{loader.finish()!}
	}
	for uri in virtual {
		root := input.roots[0] or { return error('missing import root') }
		search := capture.search(root)!
		mut loader := Loader{ capture: capture, search: search }
		loader.schedule(ModuleLayout{ base: uri })
		workspaces << Workspace{loader.finish()!}
	}
	return workspaces
}

struct Loader {
	capture &Capture
	search  Search
mut:
	pending   []ModuleLayout
	scheduled map[string]bool
	modules   []Module[&CapturedFile]
}

fn (mut d Loader) finish() ![]Module[&CapturedFile] {
	mut cursor := 0
	for cursor < d.pending.len {
		d.capture.inputs.control.check()!
		d.module(d.pending[cursor])!
		cursor++
	}
	return d.modules
}

fn (mut d Loader) schedule(layout ModuleLayout) string {
	root := layout.base
	if root !in d.scheduled {
		d.scheduled[root] = true
		d.pending << layout
	}
	return root
}

fn (mut d Loader) module(layout ModuleLayout) ! {
	root := layout.base
	physical := os.is_abs_path(root)
	files := if physical {
		d.capture.directory(layout)!
	} else {
		[d.capture.file(root, false)!]
	}
	search_root := if physical { root } else { d.search.roots[0] }
	mut imports := map[string]bool{}
	for file in files {
		for path in file.imports.paths { imports[path] = true }
	}
	mut paths := imports.keys()
	paths.sort()
	mut targets := []Directory{cap: paths.len + d.capture.implicit.len}
	for path in paths {
		location := d.resolve(search_root, path)!
		if location != '' { targets << Directory{path, location} }
	}
	for directory in d.capture.implicit {
		if root == directory.path { continue }
		layout_target := d.capture.import_layout(directory.path)!
		if layout_target.base == root { continue }
		location := d.schedule(layout_target)
		targets << Directory{directory.module_path, location}
	}
	identity := ResolvedModule{layout, targets}
	d.modules << Module[&CapturedFile]{identity, files}
}

fn (mut d Loader) resolve(importer string, path string) !string {
	parts := path.split('.')
	if !parts.all(it.is_identifier()) {
		return error('invalid import path: ${path}')
	}
	local := d.find(importer, parts)!
	if local != '' { return local }
	for root in d.search.roots {
		if root == importer { continue }
		found := d.find(root, parts)!
		if found != '' { return found }
	}
	mut current := importer
	for {
		if current == d.search.root || current in d.search.roots {
			break
		}
		listing := d.capture.known(current)!
		if listing.contains('.v.mod.stop') {
			return ''
		}
		parent := os.dir(current)
		if parent == current {
			break
		}
		current = parent
		found := d.find(current, parts)!
		if found != '' {
			return found
		}
	}
	if parts[0] == os.file_name(d.search.root) {
		return d.find(d.search.root, parts[1..])
	}
	return ''
}

fn (mut d Loader) find(root string, parts []string) !string {
	mut current := root
	for part in parts {
		listing := d.capture.known(current)!
		if !listing.contains(part) { return '' }
		entry := listing.entry(part)!
		if !entry.kind.has(.directory) { return '' }
		current = entry.resolve(d.capture.fs)!
	}
	return d.schedule(d.capture.import_layout(current)!)
}
