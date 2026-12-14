module project

import os
import strings
import v.vmod
import modules.ast { ImportSummary }
import modules.lexer { Scanner }
import modules.parser { ParseBuffer }

type OverlayEntries = map[string][]EntryPath

struct ModuleSources {
	layout ModuleLayout
mut:
	files    []string
	summary  ?&ImportSummary
	resolved ?&ResolvedModule
	local    bool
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

fn (s &ModuleSources) separate(uri string, mut c Capture) !bool {
	first := s.files[0] or { return true }
	test := c.file(uri)!.module_name
	owner := c.file(first)!.module_name
	if test == owner { return false }
	return test !in ['', 'main'] || owner !in ['', 'main']
}

struct Package {
	sources ModuleLayout
	members []string
}

fn Package.parse_manifest(content string) !vmod.Manifest {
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

fn Capture.open(env Discovery, inputs SourceInputs) !&Capture {
	overlays := inputs.entries(env.config, PathMapping{})!
	return &Capture{ Discovery: env, inputs: inputs, overlays: overlays }
}

fn (capture &Capture) local() []string {
	mut local := []string{cap: capture.sources.len}
	for _, source in capture.modules {
		if source.local { local << source.files }
	}
	return local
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
		parent := LocalPath(listing.path).parent() or { break }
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

fn (mut c Capture) package(dir DirectoryListing) !Package {
	if known := c.packages[dir.path] { return known }
	if !dir.entries.includes('v.mod') {
		layout := ModuleLayout{ base: dir.path }
		return Package{ sources: layout }
	}
	path := os.join_path_single(dir.path, 'v.mod')
	content := c.inputs.disk(LocalPath.uri(path)!) or { c.fs.read(path)! }
	manifest := Package.parse_manifest(content)!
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

fn (mut c Capture) module_directory(base string) !string {
	owner := c.enclosing(c.known(base)!)!
	if c.package(owner)!.sources.base == base { return owner.path }
	return base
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
		c.schedule_folder(dir, mut pending)!
	}
	return seen.keys().map(SourceRoot(it))
}

fn (mut c Capture) schedule_folder(dir DirectoryListing,
	mut pending []string) ! {
	mut loader := c.loader(dir)!
	mut layout := loader.layout.owner(dir.path)
	if dir.path == loader.root { layout = c.import_layout(dir.path)! }
	loader.schedule(layout)
	package := c.package(dir)!
	for pattern in package.members {
		pending << c.member_paths(dir.path, pattern)!
	}
}

fn (mut c Capture) import_paths(root SourceRoot, mut paths []string) ! {
	for relative in c.directories_in(root, .imports)! {
		parts := relative.split(os.path_separator)
		if !parts.all(it.is_identifier()) { continue }
		paths << parts.join('.')
	}
}

fn (mut c Capture) directories_in(root SourceRoot,
	scope DirectoryScope) ![]string {
	mut dirs := c.import_directories(root, scope)!
	for directory, _ in c.overlays {
		if !root.contains(directory) { continue }
		dirs << directory[root.len..].trim_left(os.path_separator)
	}
	return dirs
}

fn (mut c Capture) import_directories(root string,
	scope DirectoryScope) ![]string {
	control := c.inputs.control
	if c.fs is Disk {
		if paths := GitDirectories.read(root, control) { return paths }
	}
	mut directories := []string{}
	mut seen := map[string]bool{}
	mut pending := ['']
	for pending.len > 0 {
		control.poll(0)!
		relative := pending.pop()
		path := os.join_path(root, relative)
		dir := c.listing(path) or { continue }
		if dir.path in seen { continue }
		seen[dir.path] = true
		if dir.scan(relative, scope, mut pending) { directories << relative }
	}
	return directories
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
		paths = c.expand_part(part, mut paths)!
	}
	return paths.filter(c.is_directory(it)!)
}

fn (mut c Capture) expand_part(part string, mut paths []string) ![]string {
	if !part.contains_any('*?[') {
		return paths.map(os.norm_path(os.join_path_single(it, part)))
	}
	mut matches := []string{}
	mut seen := map[string]bool{}
	for i := 0; i < paths.len; i++ {
		c.inputs.control.poll(0)!
		if !c.is_directory(paths[i])! { continue }
		dir := c.listing(paths[i])!
		if dir.path in seen { continue }
		seen[dir.path] = true
		dir.expand(part, mut matches, mut paths)!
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
