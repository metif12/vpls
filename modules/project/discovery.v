module project

import os
import strings
import v.vmod
import modules.ast { ImportSummary }
import modules.lexer { Scanner }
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

fn (s &SourceInputs) overlay(uri string) ?string {
	mut buffer := s.overlays[uri] or { return none }
	return buffer.snapshot().content
}

fn (s &SourceInputs) capture(uri string, disk ?string) !CapturedFile {
	content := s.overlay(uri) or { disk or { '' } }
	if cache := s.cache {
		if imports := cache.cached_imports(uri, content) {
			return CapturedFile{ disk: disk, imports: imports }
		}
	}
	mut buffer := s.parsing
	parsed := buffer.imports(content, s.control)!
	imports := ImportSummary.read(parsed.tree.root())
	if parsed.tree.source.len < content.len {
		return CapturedFile{ disk: disk, imports: imports }
	}
	return CapturedFile{disk, parsed, imports}
}

pub struct Discovery {
	roots []string
pub:
	fs       FileSystem  @[required]
	config   BuildConfig @[required]
	implicit []Directory
}

pub fn Discovery.new(fs FileSystem, config BuildConfig, roots []string) !Discovery {
	mut paths := []string{cap: roots.len}
	for path in roots {
		root := fs.canonical(os.norm_path(path))!
		if root in paths { continue }
		kind := fs.kind(root)!
		if !kind.has(.directory) { return error('expected directory: ${path}') }
		paths << root
	}
	return Discovery{ fs: fs, config: config, roots: paths }
}

pub fn (env Discovery) read(uri string) !string {
	return env.fs.read(LocalPath.from_uri(uri)!)
}

@[params]
pub struct WorkspaceInputs {
pub:
	directories []string
	files       []string
	sources     SourceInputs
}

pub fn (env Discovery) discover(input WorkspaceInputs) !Workspace {
	mut capture := Capture.open(env, input.sources)!
	folders := capture.folders(input.directories)!
	for uri in input.files {
		input.sources.control.poll(0)!
		capture.include_file(uri)!
	}
	mut local := []string{}
	mut contexts := []ModuleSet{cap: capture.loaders.len}
	for _, mut loader in capture.loaders {
		contexts << loader.load(folders, mut local)!
	}
	selection := SourceSelection{
		config:      env.config
		directories: capture.directories
	}
	groups := ModuleSet.coalesce(contexts)
	return Workspace{groups, capture.sources, selection, local}
}

@[heap]
struct Capture {
	Discovery
	inputs SourceInputs
mut:
	headers     ?ImportHeaders
	sources     CapturedSources
	extras      map[string][]string
	overlays    OverlayEntries
	sites       map[string]ModuleSite
	listings    map[string]DirectoryListing
	packages    map[string]Package
	loaders     map[string]&Loader
	modules     map[string]&ModuleSources
	directories map[string]bool
}

type OverlayEntries = map[string][]EntryPath

fn Capture.open(env Discovery, inputs SourceInputs) !&Capture {
	overlays := inputs.entries(env.config, PathMapping{})!
	return &Capture{ Discovery: env, inputs: inputs, overlays: overlays }
}

fn (s &SourceInputs) entries(config BuildConfig,
	paths PathMapping) !OverlayEntries {
	mut overlays := OverlayEntries{}
	for uri, _ in s.overlays {
		s.control.poll(0)!
		if !uri.starts_with('file:') { continue }
		path := paths.project(LocalPath.from_uri(uri)!)
		name := os.file_name(path)
		if !config.accepts(name) { continue }
		overlays[os.dir(path)] << EntryPath{name, path, .file}
	}
	return overlays
}

fn (mut c Capture) file(uri string, on_disk bool) !&ImportSummary {
	if mut cache := c.headers {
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
	return c.context(owner.path, c.package(owner)!.sources)
}

fn (mut c Capture) context(root string, layout ModuleLayout) &Loader {
	if loader := c.loaders[root] { return loader }
	mut paths := []string{cap: c.roots.len + 1}
	if layout.base != '' { paths << layout.base }
	for path in c.roots {
		if path != layout.base { paths << path }
	}
	loader := &Loader{ capture: c, root: root, paths: paths, layout: layout }
	c.loaders[root] = loader
	return loader
}

struct ModuleSources {
	files   []string
	unsaved map[string]bool
mut:
	summary ?&ImportSummary
}

fn (mut m ModuleSources) header(mut capture Capture) !&ImportSummary {
	if known := m.summary { return known }
	mut files := []&ImportSummary{cap: m.files.len}
	for uri in m.files {
		capture.inputs.control.poll(0)!
		disk := uri.starts_with('file:') && uri !in m.unsaved
		files << capture.file(uri, disk)!
	}
	result := ImportSummary.merge(files)
	m.summary = result
	return result
}

fn (mut c Capture) inventory(layout ModuleLayout) !&ModuleSources {
	if known := c.modules[layout.base] { return known }
	if !os.is_abs_path(layout.base) {
		return &ModuleSources{ files: [layout.base] }
	}
	mut result := SourceInventory{
		config:   c.config
		control:  c.inputs.control
		overlays: c.overlays
	}
	root := c.known(layout.base)!
	nested := root.path in layout.subdirs
	depth := if nested { ScanDepth.recursive } else { .directory }
	result.scan(root, depth)!
	for path in layout.subdirs {
		if path in result.visited { continue }
		listing := c.known(path)!
		if listing.entries.includes('v.mod') { continue }
		result.scan(listing, .recursive)!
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
	content := c.inputs.disk(LocalPath.uri(path)!) or { c.fs.read(path)! }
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
		c.inputs.control.poll(0)!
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
		c.inputs.control.poll(0)!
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
	mut scan := Scanner{ source: content }
	mut source := strings.new_builder(content.len)
	mut previous_word := false
	for {
		token := scan.next() or { break }
		kind := token.kind
		if kind.is_trivia() { continue }
		word := kind.is_word() || kind == .number
		if word && previous_word { source.write_u8(` `) }
		previous_word = word
		source.write_string(content.substr_unsafe(token.start, token.end))
	}
	if scan.finish().len != 0 { return error('invalid manifest token') }
	if source.len == 0 { return vmod.Manifest{} }
	return vmod.decode(source.str())
}

struct ModuleSite {
	loader &Loader
	layout ModuleLayout
}

fn (mut c Capture) site(path string) !ModuleSite {
	if known := c.sites[path] { return known }
	dir := c.listing(path)!
	loader := c.loader(dir)!
	site := ModuleSite{loader, loader.layout.owner(dir.path)}
	c.sites[path] = site
	return site
}

fn (mut c Capture) include_file(uri string) ! {
	if !uri.starts_with('file:') {
		mut loader := c.context('', ModuleLayout{})
		loader.schedule(ModuleLayout{ base: uri })
		return
	}
	path := LocalPath.from_uri(uri)!
	dir := c.listing(os.dir(path))!
	site := c.site(dir.path)!
	if site.layout.base != site.loader.layout.base {
		site.loader.schedule(site.loader.layout)
	}
	site.loader.schedule(site.layout)
	if uri in c.inputs.overlays {
		c.extras[dir.path] << uri
		return
	}
	entry := dir.entry(os.file_name(path))!
	if entry.kind.has(.file) {
		c.extras[dir.path] << LocalPath.uri(entry.resolve(c.fs)!)!
	}
}

struct Loader {
	capture &Capture
	root    string
	paths   []string
	layout  ModuleLayout
mut:
	pending   []ModuleLayout
	scheduled map[string]int
	bindings  map[string]ModuleLayout
}

fn (mut d Loader) load(roots []SourceRoot, mut uris []string) ![]ModuleSet {
	entries := d.pending.len
	mut modules := ModuleSet{ cap: entries }
	mut edges := ModuleEdges{}
	for slot := 0; slot < d.pending.len; slot++ {
		d.capture.inputs.control.poll(0)!
		layout := d.pending[slot]
		input, active := d.module(layout)!
		edges << active
		modules << input
		if slot < entries || roots.any(it.contains(layout.base)) {
			uris << input.files
		}
	}
	return d.programs(modules, edges, entries)
}

fn (d &Loader) programs(modules ModuleSet, edges ModuleEdges,
	entries int) []ModuleSet {
	if !modules.any((it.path as ResolvedModule).globals) { return [modules] }
	mut potential := ModuleEdges{}
	mut builds := map[int]ModuleSet{}
	mut covered := []bool{len: entries}
	for root in 0 .. entries {
		if covered[root] { continue }
		mut linked := [root]
		active := edges.visit(mut linked)
		if linked.len == modules.len { return [modules] }
		if potential.len == 0 { potential = d.import_edges(modules) }
		for slot in linked {
			if slot >= entries { continue }
			covered[slot] = true
			builds.delete(slot)
		}
		mut included := [root]
		potential.visit(mut included)
		included.sort()
		program := included.map(modules[it].linked(active[it]))
		builds[root] = ModuleSet(program)
	}
	return builds.values()
}

fn (d &Loader) import_edges(modules ModuleSet) ModuleEdges {
	mut edges := ModuleEdges{ cap: modules.len }
	for group in modules {
		path := group.path as ResolvedModule
		edges << path.targets.map(d.scheduled[it.path])
	}
	return edges
}

fn (mut d Loader) schedule(layout ModuleLayout) int {
	if slot := d.scheduled[layout.base] { return slot }
	slot := d.pending.len
	d.scheduled[layout.base] = slot
	d.pending << layout
	return slot
}

fn (mut d Loader) module(layout ModuleLayout) !(Module[string], []int) {
	root := layout.base
	mut source := d.capture.inventory(layout)!
	header := source.header(mut d.capture)!
	mut conditions := BuildConditions{}
	platform := d.capture.config.target
	implicit := d.capture.implicit
	capacity := header.paths.len + implicit.len
	mut targets := []Directory{cap: capacity}
	mut links := []int{cap: capacity}
	mut active := false
	paths := header.paths
	for slot, edge in paths {
		enabled := conditions.evaluate(edge.guard, platform) or { false }
		active = active || enabled
		next := slot + 1
		if next < paths.len && paths[next].path == edge.path { continue }
		target := d.resolve(root, edge.path)!
		linked := active
		active = false
		if target.base == '' { continue }
		id := d.schedule(target)
		targets << Directory{edge.path, target.base}
		if linked { links << id }
	}
	for directory in implicit {
		if root == directory.path { continue }
		layout_target := d.capture.import_layout(directory.path)!
		if layout_target.base == root { continue }
		links << d.schedule(layout_target)
		targets << Directory{directory.module_path, layout_target.base}
	}
	path := ResolvedModule{
		ModuleLayout: layout
		targets:      targets
		import_path:  d.module_path(root)
		conditions:   conditions
		globals:      header.globals
	}
	return Module[string]{path, source.files}, links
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

fn (mut d Loader) resolve(importer string, path string) !ModuleLayout {
	parts := path.split('.')
	if !parts.all(it.is_identifier()) {
		return error('invalid import path: ${path}')
	}
	physical := os.is_abs_path(importer)
	if physical && importer != d.layout.base {
		local := d.find(importer, parts)!
		if local.base != '' { return local }
	}
	target := d.bindings[path] or {
		found := d.search(parts)!
		d.bindings[path] = found
		found
	}
	if target.base != '' || !physical { return target }
	mut current := importer
	for {
		listing := d.capture.known(current)!
		if listing.entries.includes('.v.mod.stop') { return ModuleLayout{} }
		parent := os.dir(current)
		if parent == current { break }
		kind := d.capture.fs.kind(parent) or { return err }
		if !kind.has(.directory) { break }
		current = parent
		if current in d.paths { continue }
		found := d.find(current, parts)!
		if found.base != '' { return found }
	}
	if parts[0] == os.file_name(d.root) {
		return d.find(d.root, parts[1..])
	}
	return ModuleLayout{}
}

fn (mut d Loader) search(parts []string) !ModuleLayout {
	for root in d.paths {
		found := d.find(root, parts)!
		if found.base != '' { return found }
	}
	return ModuleLayout{}
}

fn (mut d Loader) find(root string, parts []string) !ModuleLayout {
	mut current := root
	for part in parts {
		listing := d.capture.known(current)!
		if !listing.entries.includes(part) { return ModuleLayout{} }
		entry := listing.entry(part)!
		if !entry.kind.has(.directory) { return ModuleLayout{} }
		current = entry.resolve(d.capture.fs)!
	}
	layout := d.capture.import_layout(current)!
	if d.capture.inventory(layout)!.files.len == 0 { return ModuleLayout{} }
	return layout
}
