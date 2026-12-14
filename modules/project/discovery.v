module project

import os
import modules.ast { ImportSummary }
import modules.vfs { FileId, Store }
import modules.text { EditBuffer }
import modules.parser { Parse, ParseBuffer }
import modules.task { Control }

pub interface SourceCache {
	summary(id ?FileId, content string) ?&ImportSummary
}

pub struct CapturedFile {
pub:
	disk    ?string
	syntax  ?&Parse
	imports &ImportSummary = ast.no_imports
}

pub type CapturedSources = map[string]CapturedFile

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

pub fn (env Discovery) resolve_path(path string) !string {
	mut parent := LocalPath(path)
	for {
		root := env.fs.canonical(parent) or {
			if !os.is_not_exist(err) { return err }
			parent = parent.parent() or { break }
			continue
		}
		return LocalPath(path).rebase(parent, root)
	}
	return error_with_code('missing filesystem root', os.error_code_noent)
}

pub fn (source &Discovery) run_file(uri string) !RunFile {
	c := source.config
	path := LocalPath.from_uri(uri)!
	file := os.file_name(path)
	regular := c.accepts(file)
	if regular && !file.contains('_default.') {
		return RunFile{path, .program}
	}
	test := c.test_file(file)
	if !test && !regular {
		return error('file is excluded from the current build')
	}
	directory := DirectoryListing.read(source.fs, os.dir(path))!
	selected := LocalPath.uri(path)! in directory.sources(c)!
	if selected && !test { return RunFile{path, .program} }
	if test && !selected { return RunFile{path, .test} }
	return error('entry point is excluded from this module')
}

pub fn (env Discovery) imports(uri string,
	inputs ImportInputs) !ImportLookup {
	if !uri.starts_with('file:') { return ImportModules{} }
	dir := os.dir(LocalPath.from_uri(uri)!)
	mut capture := Capture.open(env, inputs.SourceInputs)!
	capture.headers = inputs.headers
	site := capture.site(dir)!
	return &DirectoryImports{ ModuleSite: site }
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

pub fn (env Discovery) rename_files(moves PathRenames,
	input WorkspaceInputs) !RenamePlan {
	paths := moves.resolved(env)!
	preview := paths.preview(env.fs)
	mut before := Capture.open(env, input.sources)!
	future := Discovery{ ...env, fs: preview }
	sources := SourceInputs{ control: input.sources.control }
	overlays := input.sources.entries(env.config, preview.paths.forward)!
	after := &Capture{
		Discovery: future
		inputs:    sources
		overlays:  overlays
	}
	mut rename := ModuleRelocation{
		paths:  preview.paths
		before: before
		after:  after
	}
	rename.index(input)!
	for _, mut loader in before.loaders { rename.resolve(mut loader)! }
	return rename.plan
}
