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

fn (mut c Capture) search(directory string) !Search {
	roots := c.roots
	mut listing := c.listing(directory)!
	entry := listing.path
	for !listing.contains('v.mod') && !listing.contains('.v.mod.stop') {
		parent := os.dir(listing.path)
		if parent == listing.path { break }
		listing = c.known(parent)!
	}
	found := listing.contains('v.mod')
	root := if found { listing.path } else { entry }
	if search := c.scopes[root] { return search }
	source := if found {
		path := os.join_path_single(root, 'v.mod')
		uri := Directory.uri(path)!
		content := c.inputs.disk(uri) or { c.fs.read(path)! }
		base := Search.base_url(content)!
		os.join_path_single(root, base)
	} else {
		entry
	}
	sources := c.listing(os.norm_path(source))!.path
	mut paths := [sources]
	for root_path in roots {
		path := c.listing(os.norm_path(root_path))!.path
		if path !in paths { paths << path }
	}
	search := Search{root, paths}
	c.scopes[root] = search
	return search
}

fn (mut c Capture) directory(root string) ![]&CapturedFile {
	if cached := c.modules[root] { return cached }
	listing := c.listing(root)!
	selected := listing.sources(c.config)!
	opened := c.opened[root]
	mut files := []&CapturedFile{cap: selected.len + opened.len}
	for uri in selected {
		c.inputs.control.check()!
		files << c.file(uri, true)!
	}
	for uri in opened {
		if uri !in selected { files << c.file(uri, false)! }
	}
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
	root  string   @[required]
	roots []string @[required]
}

fn Search.base_url(content string) !string {
	input := Lexed.new(content)
	if input.diagnostics.len > 0 {
		return error('invalid manifest token')
	}
	mut source := strings.new_builder(content.len)
	mut tokens := 0
	mut previous_word := false
	for slot, kind in input.kinds {
		if kind.is_trivia() || kind == .eof { continue }
		word := kind.is_word() || kind == .number
		if word && previous_word { source.write_u8(` `) }
		previous_word = word
		tokens++
		token := input.token(slot)
		source.write_string(content.substr_unsafe(token.start, token.end))
	}
	if tokens == 0 { return '' }
	return vmod.decode(source.str())!.base_url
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
		group.schedule(path)
	}
	mut workspaces := []Workspace{cap: groups.len + virtual.len}
	for _, mut loader in groups {
		workspaces << Workspace{loader.finish()!}
	}
	for uri in virtual {
		root := input.roots[0] or { return error('missing import root') }
		search := capture.search(root)!
		mut loader := Loader{ capture: capture, search: search }
		loader.schedule(uri)
		workspaces << Workspace{loader.finish()!}
	}
	return workspaces
}

struct Loader {
	capture &Capture
	search  Search
mut:
	pending   []string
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

fn (mut d Loader) schedule(path string) {
	if path in d.scheduled {
		return
	}
	d.scheduled[path] = true
	d.pending << path
}

fn (mut d Loader) module(root string) ! {
	physical := os.is_abs_path(root)
	files := if physical {
		d.capture.directory(root)!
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
		if root == directory.path {
			continue
		}
		targets << directory
	}
	for target in targets { d.schedule(target.path) }
	identity := ResolvedModule{root, targets}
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
		current = os.join_path_single(listing.path, part)
		kind := d.capture.fs.kind(current)!
		if kind.has(.link) {
			current = d.capture.fs.canonical(current)!
		}
		if !kind.has(.directory) { return '' }
	}
	return current
}
