module project

import os
import strings
import v.vmod
import modules.ast { ImportSummary }
import modules.lexer { Scanner }
import modules.vfs { FileId, Store }
import modules.text { EditBuffer }
import modules.parser { Parse, ParseBuffer }
import modules.task { Control }

pub interface SourceCache {
	summary(id ?FileId, content string) ?&ImportSummary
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
		header := cache.summary(s.store.id(uri), content)
		if header != none { return CapturedFile{disk, none, header} }
	}
	parsed := s.parsing.imports(content, s.control)!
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

pub enum WorkspaceScope {
	dependencies
	symbols
	consumers
}

@[params]
pub struct WorkspaceInputs {
pub:
	directories []string
	files       []string
	sources     SourceInputs
	scope       WorkspaceScope
	headers     ?ImportHeaders
}

pub fn (env Discovery) discover(input WorkspaceInputs) !Workspace {
	mut capture := Capture.open(env, input.sources)!
	capture.headers = input.headers
	folders := capture.folders(input.directories)!
	for uri in input.files {
		input.sources.control.poll(0)!
		capture.include_file(uri)!
	}
	scope := input.scope
	if scope != .dependencies {
		for root in folders { capture.expand(root, scope)! }
	}
	if input.headers != none { capture.prefetch(capture.local())! }
	mut contexts := []ModuleSet{cap: capture.loaders.len}
	for _, mut loader in capture.loaders {
		if loader.pending.len == 0 { continue }
		contexts << loader.load(folders)!
	}
	selection := SourceSelection{
		config:      env.config
		directories: capture.directories
	}
	groups := ModuleSet.coalesce(contexts)
	return Workspace{groups, capture.sources, selection, capture.local()}
}

fn (capture &Capture) local() []string {
	mut local := []string{cap: capture.sources.len}
	for _, source in capture.modules {
		if source.local { local << source.files }
	}
	return local
}

@[heap]
struct Capture {
	Discovery
	inputs SourceInputs
mut:
	headers     ?ImportHeaders
	sources     CapturedSources
	overlays    OverlayEntries
	sites       map[string]ModuleSite
	imports     map[string]&ImportSearch
	listings    map[string]DirectoryListing
	packages    map[string]Package
	loaders     map[string]&Loader
	modules     map[string]&ModuleSources
	directories SourceDirectories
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

fn (mut c Capture) cached(uri string) ?&ImportSummary {
	if known := c.sources[uri] { return known.imports }
	mut cache := c.headers?
	header := cache.header(uri)?
	if uri in c.inputs.overlays { return none }
	c.sources[uri] = CapturedFile{ imports: header }
	return header
}

fn (mut c Capture) persisted(uri string) !bool {
	if !uri.starts_with('file:') { return false }
	if uri !in c.inputs.overlays { return true }
	path := LocalPath.from_uri(uri)!
	return c.known(os.dir(path))!.entries.includes(os.file_name(path))
}

fn (mut c Capture) file(uri string) !&ImportSummary {
	if prior := c.cached(uri) { return prior }
	mut disk := c.inputs.disk(uri)
	if disk == none && c.persisted(uri)! { disk = c.read(uri)! }
	file := c.inputs.capture(uri, disk)!
	header := CapturedFile{ imports: file.imports }
	c.sources[uri] = if c.headers == none { file } else { header }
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
	layout ModuleLayout
mut:
	files    []string
	summary  ?&ImportSummary
	resolved ?&ResolvedModule
	local    bool
}

fn (c &Capture) read_batch(files []string) ![]CapturedFile {
	control := c.inputs.control
	mut buffer := ParseBuffer{ limit: c.inputs.parsing.limit }
	mut batch := []CapturedFile{cap: files.len / disk_workers + 1}
	for slot := 0; slot < files.len; slot += disk_workers {
		control.poll(0)!
		content := c.read(files[slot])!
		batch << c.parse(content, mut buffer)!
	}
	return batch
}

fn (c &Capture) parse(code string, mut buffer ParseBuffer) !CapturedFile {
	control := c.inputs.control
	if c.headers != none {
		header := buffer.imports(code, control)!
		imports := ImportSummary.read(header.tree.root())
		return CapturedFile{ imports: imports }
	}
	syntax := buffer.source(code, .declarations, control)!
	imports := ImportSummary.read(syntax.tree.root())
	return CapturedFile{code, syntax, imports}
}

fn (mut c Capture) prefetch(uris []string) ! {
	if c.inputs.cache == none || c.fs !is Disk { return }
	if uris.len <= disk_workers { return }
	mut files := DiskFiles{ cap: uris.len }
	for uri in uris {
		if uri in c.inputs.overlays || c.cached(uri) != none { continue }
		if c.inputs.store.id(uri) == none { files << uri }
	}
	if files.len <= disk_workers { return }
	batches := files.collect[CapturedFile, &Capture](&c)!
	for slot, uri in files {
		batch := batches[slot % disk_workers]
		c.sources[uri] = batch[slot / disk_workers]
	}
}

fn (mut m ModuleSources) header(mut capture Capture) !&ImportSummary {
	if known := m.summary { return known }
	mut files := []&ImportSummary{cap: m.files.len}
	for uri in m.files {
		capture.inputs.control.poll(0)!
		files << capture.file(uri)!
	}
	result := ImportSummary.merge(files)
	m.summary = result
	return result
}

fn (mut c Capture) inventory(layout ModuleLayout) !&ModuleSources {
	if known := c.modules[layout.base] { return known }
	if !os.is_abs_path(layout.base) {
		source := &ModuleSources{ layout: layout, files: [layout.base] }
		c.modules[layout.base] = source
		return source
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
	for path, dir in result.visited { c.directories[path] = dir }
	module_files := &ModuleSources{
		layout: layout
		files:  result.sources()
	}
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

fn (mut c Capture) expand(root SourceRoot, scope WorkspaceScope) ! {
	package := c.package(c.known(root)!)!
	if package.members.len > 0 { return }
	for relative in c.directories_in(root, .workspace)! {
		c.inputs.control.poll(0)!
		if relative == '' { continue }
		if relative.starts_with('.') { continue }
		if relative.contains(os.path_separator + '.') { continue }
		path := os.join_path_single(root, relative)
		dir := c.known(path) or { continue }
		loader := c.loader(dir) or { continue }
		layout := loader.layout.owner(path)
		mut sources := c.inventory(layout) or { continue }
		if sources.files.len == 0 { continue }
		sources.local = true
		if scope == .consumers { loader.schedule(layout) }
	}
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
	dir := os.dir(path)
	site := c.site(dir)!
	mut source := c.inventory(site.layout)!
	if c.config.test_file(path) && source.separate(uri, mut c)! {
		site.loader.schedule(ModuleLayout{ base: uri })
		return
	}
	site.loader.schedule(site.loader.layout)
	site.loader.schedule(site.layout)
	if uri in source.files { return }
	mut member := uri
	if uri !in c.inputs.overlays {
		entry := c.listing(dir)!.entry(os.file_name(path))!
		if !entry.kind.has(.file) { return }
		member = LocalPath.uri(entry.resolve(c.fs)!)!
		if member in source.files { return }
	}
	source.files << member
}

fn (s &ModuleSources) separate(uri string, mut c Capture) !bool {
	first := s.files[0] or { return true }
	test := c.file(uri)!.module_name
	owner := c.file(first)!.module_name
	if test == owner { return false }
	return test !in ['', 'main'] || owner !in ['', 'main']
}

struct Loader {
	capture &Capture
	root    string
	paths   []string
	layout  ModuleLayout
mut:
	pending   []ModuleLayout
	scheduled map[string]int
}

fn (mut d Loader) load(roots []SourceRoot) ![]ModuleSet {
	entries := d.pending.len
	mut modules := ModuleSet{ cap: entries }
	mut edges := ModuleEdges{ cap: entries }
	for slot := 0; slot < d.pending.len; slot++ {
		d.capture.inputs.control.poll(0)!
		layout := d.pending[slot]
		mut source := d.capture.inventory(layout)!
		if roots.len == 0 { d.capture.prefetch(source.files)! }
		known := source.local || slot < entries
		source.local = known || roots.any(it.contains(layout.base))
		input, active := source.bind(mut d)!
		edges << active
		modules << input
	}
	return d.programs(modules, edges, entries)
}

fn (d &Loader) programs(modules ModuleSet, edges ModuleEdges,
	entries int) []ModuleSet {
	providers := modules.any((it.path as &ResolvedModule).globals)
	if !providers { return [modules] }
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
		path := group.path as &ResolvedModule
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

fn (mut s ModuleSources) bind(mut loader Loader) !(Module[string], []int) {
	root := s.layout.base
	header := s.header(mut loader.capture)!
	mut conditions := BuildConditions{}
	platform := loader.capture.config.target
	implicit := loader.capture.implicit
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
		target := loader.resolve(root, edge.path)!
		linked := active
		active = false
		if target.base == '' { continue }
		id := loader.schedule(target)
		targets << Directory{edge.path, target.base}
		if linked { links << id }
	}
	for directory in implicit {
		if root == directory.path { continue }
		layout_target := loader.capture.import_layout(directory.path)!
		if layout_target.base == root { continue }
		links << loader.schedule(layout_target)
		targets << Directory{directory.module_path, layout_target.base}
	}
	import_path := loader.module_path(root)
	if prior := s.resolved {
		same := prior.import_path == import_path
		existing := Module[string]{prior, s.files}
		if same && prior.targets == targets { return existing, links }
	}
	path := &ResolvedModule{
		ModuleLayout: s.layout
		targets:      targets
		import_path:  import_path
		conditions:   conditions
		globals:      header.globals
	}
	s.resolved = path
	return Module[string]{path, s.files}, links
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

struct ImportSearch {
	parts []string
mut:
	found map[string]ModuleLayout
}

fn (mut c Capture) search(path string) !&ImportSearch {
	if known := c.imports[path] { return known }
	parts := path.split('.')
	if !parts.all(it.is_identifier()) {
		return error('invalid import path: ${path}')
	}
	search := &ImportSearch{ parts: parts }
	c.imports[path] = search
	return search
}

fn (mut d Loader) resolve(importer string, path string) !ModuleLayout {
	mut c := d.capture
	mut search := c.search(path)!
	mut dir := importer
	test := importer.starts_with('file:')
	if test { dir = os.dir(LocalPath.from_uri(importer)!) }
	physical := os.is_abs_path(dir)
	if physical && dir != d.layout.base {
		local := search.at(dir, mut c)!
		if local.base != '' { return local }
	}
	if test && search.names_directory(dir) {
		layout := c.site(dir)!.layout
		mut source := c.inventory(layout)!
		header := source.header(mut c)!
		if header.module_name == search.parts.last() { return layout }
	}
	for root in d.paths {
		target := search.at(root, mut c)!
		if target.base != '' { return target }
	}
	if !physical { return ModuleLayout{} }
	mut current := dir
	for {
		listing := c.known(current)!
		if listing.entries.includes('.v.mod.stop') { return ModuleLayout{} }
		parent := os.dir(current)
		if parent == current { break }
		if parent !in c.listings && !c.is_directory(parent)! { break }
		current = parent
		if current in d.paths { continue }
		found := search.at(current, mut c)!
		if found.base != '' { return found }
	}
	if search.parts[0] == os.file_name(d.root) {
		return c.find(d.root, search.parts[1..])
	}
	return ModuleLayout{}
}

fn (s &ImportSearch) names_directory(dir string) bool {
	separator := os.path_separator
	return dir.ends_with(separator + s.parts.join(separator))
}

fn (mut s ImportSearch) at(root string, mut tree Capture) !ModuleLayout {
	if known := s.found[root] { return known }
	dir := tree.known(root)!
	if !dir.entries.includes(s.parts[0]) { return ModuleLayout{} }
	target := tree.find(root, s.parts)!
	s.found[root] = target
	return target
}

fn (mut d Capture) find(root string, parts []string) !ModuleLayout {
	mut current := root
	for part in parts {
		listing := d.known(current)!
		if !listing.entries.includes(part) { return ModuleLayout{} }
		entry := listing.entry(part)!
		if !entry.kind.has(.directory) { return ModuleLayout{} }
		current = entry.resolve(d.fs)!
	}
	layout := d.import_layout(current)!
	if d.inventory(layout)!.files.len == 0 { return ModuleLayout{} }
	return layout
}
