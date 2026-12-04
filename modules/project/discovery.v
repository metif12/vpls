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
import modules.sequence { sort_unique }

pub interface SourceCache {
	cached_imports(uri string, content string) ?&ImportSummary
}

pub struct SourceInputs {
pub:
	control  Control
	store    &Store = &Store{}
	overlays map[string]EditBuffer
	cache    ?SourceCache
	parsing  &ParseBuffer = &ParseBuffer{}
}

fn (s &SourceInputs) disk(uri string) ?string {
	return s.store.disk(s.store.id(uri)?)?.content
}

pub struct CapturedFile {
pub:
	disk    ?string
	syntax  ?&Parse
	imports &ImportSummary = ast.no_imports
}

pub type CapturedSources = map[string]CapturedFile

fn (s &SourceInputs) capture(uri string, disk ?string) !CapturedFile {
	content := if mut buffer := s.overlays[uri] {
		buffer.snapshot().content
	} else {
		disk or { '' }
	}
	if cache := s.cache {
		if imports := cache.cached_imports(uri, content) {
			return CapturedFile{ disk: disk, imports: imports }
		}
	}
	if !content.contains('import') { return CapturedFile{ disk: disk } }
	mut buffer := s.parsing
	parsed := buffer.imports(content, s.control)!
	imports := ImportSummary.read(parsed.tree.root())
	if parsed.tree.source.len < content.len {
		return CapturedFile{ disk: disk, imports: imports }
	}
	return CapturedFile{disk, parsed, imports}
}

pub struct Discovery {
	BuildEnvironment
pub:
	inputs   SourceInputs
	implicit []Directory
}

@[params]
pub struct EntryPoints {
pub:
	directories []string
	files       []string
}

pub fn (input Discovery) discover(entries EntryPoints) !Workspace {
	mut capture := Capture.open(input)!
	folders := capture.folders(entries.directories)!
	for uri in entries.files {
		input.inputs.control.check()!
		capture.include_file(uri)!
	}
	mut local := []string{}
	mut contexts := []ModuleSet{cap: capture.loaders.len}
	for _, mut loader in capture.loaders {
		contexts << loader.finish(folders, mut local)!
	}
	selection := SourceSelection{
		config:      input.config
		directories: capture.directories
	}
	groups := ModuleSet.coalesce(contexts)
	return Workspace{groups, capture.sources, selection, local}
}

@[heap]
struct Capture {
	Discovery
mut:
	headers     ?ImportHeaders
	sources     CapturedSources
	extras      map[string][]string
	overlays    map[string][]EntryPath
	listings    map[string]DirectoryListing
	packages    map[string]Package
	loaders     map[string]&Loader
	modules     map[string]&ModuleSources
	directories map[string]bool
}

fn Capture.open(input Discovery) !&Capture {
	mut capture := &Capture{ Discovery: input }
	for uri, _ in input.inputs.overlays {
		input.inputs.control.check()!
		if !uri.starts_with('file:') { continue }
		path := LocalPath.from_uri(uri)!
		name := os.file_name(path)
		if !input.config.accepts(name) { continue }
		entry := EntryPath{name, path, .file}
		capture.overlays[os.dir(path)] << entry
	}
	return capture
}

fn (mut c Capture) file(uri string, on_disk bool) !&ImportSummary {
	if cache := c.headers {
		if header := cache.header(uri) { return header }
	}
	if known := c.sources[uri] {
		if !on_disk || known.disk != none { return known.imports }
	}
	mut disk := ?string(none)
	if on_disk {
		disk = c.inputs.disk(uri) or { c.fs.read(LocalPath.from_uri(uri)!)! }
	}
	file := c.inputs.capture(uri, disk)!
	c.sources[uri] = file
	return file.imports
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
	for !listing.entries.includes('v.mod') {
		if listing.entries.includes('.v.mod.stop') { break }
		parent := os.dir(listing.path)
		if parent == listing.path { break }
		listing = c.known(parent)!
	}
	return listing
}

fn (mut c Capture) loader(entry DirectoryListing) !&Loader {
	listing := c.enclosing(entry)!
	found := listing.entries.includes('v.mod')
	owner := if found { listing } else { entry }
	if loader := c.loaders[owner.path] { return loader }
	layout := c.package(owner)!.sources
	mut paths := [layout.base]
	for root_path in c.roots {
		path := c.listing(os.norm_path(root_path))!.path
		if path !in paths { paths << path }
	}
	loader := &Loader{
		capture: c
		root:    owner.path
		paths:   paths
		layout:  layout
	}
	c.loaders[owner.path] = loader
	return loader
}

struct ModuleSources {
	files   []string
	unsaved map[string]bool
mut:
	imports ?[]string
}

fn (mut m ModuleSources) dependencies(mut capture Capture) ![]string {
	if paths := m.imports { return paths }
	mut imports := []string{}
	for uri in m.files {
		capture.inputs.control.check()!
		header := capture.file(uri, uri !in m.unsaved)!
		imports << header.paths
	}
	sort_unique(mut imports)
	m.imports = imports
	return imports
}

fn (mut c Capture) inventory(layout ModuleLayout) !&ModuleSources {
	if known := c.modules[layout.base] { return known }
	if !os.is_abs_path(layout.base) {
		uri := layout.base
		header := c.file(uri, false)!
		return &ModuleSources{
			files:   [uri]
			imports: header.paths
		}
	}
	mut result := SourceInventory{
		config:   c.config
		control:  c.inputs.control
		overlays: c.overlays
	}
	root := c.known(layout.base)!
	result.scan(root, root.path in layout.subdirs)!
	for path in layout.subdirs {
		if path in result.visited { continue }
		listing := c.known(path)!
		if !listing.entries.includes('v.mod') { result.scan(listing, true)! }
	}
	mut extras := map[string]bool{}
	for dir, _ in result.visited {
		c.directories[dir] = true
		for uri in c.extras[dir] { extras[uri] = true }
	}
	mut files := result.sources()
	if extras.len > 0 {
		for uri in files { extras.delete(uri) }
	}
	for uri, _ in extras {
		files << uri
		if uri in c.inputs.overlays { result.unsaved[uri] = true }
	}
	module_files := &ModuleSources{files, result.unsaved, none}
	c.modules[layout.base] = module_files
	return module_files
}

struct Package {
	sources ModuleLayout
	members []string
}

fn (mut c Capture) package(dir DirectoryListing) !Package {
	if known := c.packages[dir.path] { return known }
	if !dir.entries.includes('v.mod') {
		layout := ModuleLayout{ base: dir.path }
		return Package{ sources: layout }
	}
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
	package := Package{layout, manifest.workspaces}
	c.packages[dir.path] = package
	return package
}

fn (mut c Capture) import_layout(path string) !ModuleLayout {
	layout := c.package(c.known(path)!)!.sources
	if layout.base == path { return layout }
	owner := c.enclosing(c.known(layout.base)!)!
	return c.package(owner)!.sources.owner(layout.base)
}

fn (mut c Capture) folders(roots []string) ![]SourceRoot {
	if roots.len == 0 { return [] }
	mut pending := roots.clone()
	mut seen := map[string]bool{}
	for cursor := 0; cursor < pending.len; cursor++ {
		c.inputs.control.check()!
		dir := c.listing(pending[cursor])!
		if dir.path in seen { continue }
		seen[dir.path] = true
		mut loader := c.loader(dir)!
		layout := if dir.path == loader.root {
			c.import_layout(dir.path)!
		} else {
			loader.layout.owner(dir.path)
		}
		loader.schedule(layout)
		package := c.package(dir)!
		for pattern in package.members {
			pending << c.member_paths(dir.path, pattern)!
		}
	}
	return seen.keys().map(SourceRoot(it))
}

fn (mut c Capture) member_paths(root string, pattern string) ![]string {
	if pattern == '' { return [] }
	base := if os.is_abs_path(pattern) { os.path_separator } else { root }
	mut paths := [base]
	for part in pattern.split(os.path_separator) {
		if part in ['', '.'] { continue }
		if part.contains_any('*?[') {
			paths = c.matching_paths(mut paths, part)!
		} else {
			paths = paths.map(os.norm_path(os.join_path_single(it, part)))
		}
	}
	return paths.filter(c.is_directory(it)!)
}

fn (mut c Capture) matching_paths(mut paths []string, part string) ![]string {
	mut matches := []string{}
	mut seen := map[string]bool{}
	for i := 0; i < paths.len; i++ {
		c.inputs.control.check()!
		if !c.is_directory(paths[i])! { continue }
		dir := c.listing(paths[i])!
		if dir.path in seen { continue }
		seen[dir.path] = true
		children := dir.matching_directories(part)!
		if part == '**' {
			matches << dir.path
			paths << children
			continue
		}
		matches << children
	}
	return matches
}

fn (c &Capture) is_directory(path string) !bool {
	kind := c.fs.kind(path) or {
		if os.is_not_exist(err) { return false }
		return err
	}
	return kind.has(.directory)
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

fn (mut c Capture) include_file(uri string) ! {
	if !uri.starts_with('file:') {
		root := c.roots[0] or { return error('missing import root') }
		mut loader := c.loader(c.listing(root)!)!
		loader.schedule(ModuleLayout{ base: uri })
		return
	}
	path := LocalPath.from_uri(uri)!
	dir := c.listing(os.dir(path))!
	mut loader := c.loader(dir)!
	loader.schedule(loader.layout.owner(dir.path))
	if uri in c.inputs.overlays {
		c.extras[dir.path] << uri
		return
	}
	entry := dir.entry(os.file_name(path))!
	if entry.kind.has(.file) {
		c.extras[dir.path] << Directory.uri(entry.resolve(c.fs)!)!
	}
}

struct Loader {
	capture &Capture
	root    string
	paths   []string
	layout  ModuleLayout
mut:
	pending   []ModuleLayout
	scheduled map[string]bool
}

fn (mut d Loader) finish(folders []SourceRoot, mut local []string) !ModuleSet {
	entries := d.pending.len
	mut modules := ModuleSet{ cap: entries }
	for slot := 0; slot < d.pending.len; slot++ {
		d.capture.inputs.control.check()!
		layout := d.pending[slot]
		input := d.module(layout)!
		modules << input
		if slot < entries || folders.any(it.contains(layout.base)) {
			local << input.files
		}
	}
	return modules
}

fn (mut d Loader) schedule(layout ModuleLayout) string {
	root := layout.base
	if root !in d.scheduled {
		d.scheduled[root] = true
		d.pending << layout
	}
	return root
}

fn (mut d Loader) module(layout ModuleLayout) !Module[string] {
	root := layout.base
	mut source := d.capture.inventory(layout)!
	imports := source.dependencies(mut d.capture)!
	search_root := if os.is_abs_path(root) { root } else { d.paths[0] }
	capacity := imports.len + d.capture.implicit.len
	mut targets := []Directory{cap: capacity}
	for path in imports {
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
	identity := ResolvedModule{layout, targets, d.module_path(root)}
	return Module[string]{identity, source.files}
}

fn (d &Loader) module_path(directory string) string {
	if !os.is_abs_path(directory) { return '' }
	mut base := directory
	for {
		if base in d.capture.loaders || base in d.paths {
			relative := directory[base.len..].trim_left(os.path_separator)
			return relative.replace(os.path_separator, '.')
		}
		parent := os.dir(base)
		if parent == base { return '' }
		base = parent
	}
	return ''
}

fn (mut d Loader) resolve(importer string, path string) !string {
	parts := path.split('.')
	if !parts.all(it.is_identifier()) {
		return error('invalid import path: ${path}')
	}
	local := d.find(importer, parts)!
	if local != '' { return local }
	for root in d.paths {
		if root == importer { continue }
		found := d.find(root, parts)!
		if found != '' { return found }
	}
	mut current := importer
	for {
		listing := d.capture.known(current)!
		if listing.entries.includes('.v.mod.stop') { return '' }
		parent := os.dir(current)
		if parent == current { break }
		kind := d.capture.fs.kind(parent) or { return err }
		if !kind.has(.directory) { break }
		current = parent
		if current in d.paths { continue }
		found := d.find(current, parts)!
		if found != '' { return found }
	}
	if parts[0] == os.file_name(d.root) {
		return d.find(d.root, parts[1..])
	}
	return ''
}

fn (mut d Loader) find(root string, parts []string) !string {
	mut current := root
	for part in parts {
		listing := d.capture.known(current)!
		if !listing.entries.includes(part) { return '' }
		entry := listing.entry(part)!
		if !entry.kind.has(.directory) { return '' }
		current = entry.resolve(d.capture.fs)!
	}
	layout := d.capture.import_layout(current)!
	if d.capture.inventory(layout)!.files.len == 0 { return '' }
	return d.schedule(layout)
}
