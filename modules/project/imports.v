module project

import os
import v.pref
import modules.ast { ImportSummary }
import modules.sequence { SortedStrings, sort_unique }

pub interface ImportHeaders {
mut:
	header(uri string) ?&ImportSummary
}

pub interface ImportLookup {
mut:
	spellings() !SortedStrings
	exports(names SortedStrings) !ExportPaths
	resolve(path string) !ImportModule
}

pub struct ImportInputs {
	SourceInputs
pub:
	headers ImportHeaders
}

pub struct ImportModule {
	imports_caller bool
pub:
	files []string
}

pub fn (m ImportModule) allows(uri string) bool {
	if m.files.len == 0 { return false }
	return !m.imports_caller || pref.is_test_file_for_backend(uri, 'c')
}

pub struct ExportPaths {
pub:
	files map[string][]string
}

pub type ImportModules = map[string][]string

pub fn (modules ImportModules) resolve(path string) !ImportModule {
	return ImportModule{ files: modules[path] }
}

pub fn (modules ImportModules) spellings() !SortedStrings {
	mut names := SortedStrings(modules.keys())
	names.sort()
	return names
}

pub fn (modules ImportModules) exports(names SortedStrings) !ExportPaths {
	mut files := map[string][]string{}
	for path in names {
		sources := modules[path] or { continue }
		for uri in sources { files[uri] << path }
	}
	return ExportPaths{files}
}

struct DirectoryImports {
	caller string
	loader &Loader
mut:
	safe map[string]bool
}

pub fn (env BuildEnvironment) imports(uri string,
	inputs ImportInputs) !ImportLookup {
	if !uri.starts_with('file:') { return ImportModules{} }
	dir := os.dir(LocalPath.from_uri(uri)!)
	discovery := Discovery{
		BuildEnvironment: env
		inputs:           inputs.SourceInputs
	}
	mut capture := Capture.open(discovery)!
	capture.headers = inputs.headers
	loader := capture.loader(capture.listing(dir)!)!
	caller := loader.layout.owner(dir).base
	return &DirectoryImports{ caller: caller, loader: loader }
}

fn (mut search DirectoryImports) binding(path string) !string {
	dest := search.loader.resolve(search.caller, path)!
	if dest == '' || dest == search.caller { return '' }
	if !LocalPath(dest).importable_from(search.caller) { return '' }
	return dest
}

fn (mut search DirectoryImports) resolve(path string) !ImportModule {
	mut loader := search.loader
	loader.pending.clear()
	loader.scheduled.clear()
	dest := search.binding(path)!
	mut source := loader.capture.modules[dest] or { return ImportModule{} }
	header := source.header(mut loader.capture)!
	name := path.all_after_last('.')
	if header.module_name != name { return ImportModule{} }
	for i := 0; i < loader.pending.len; i++ {
		loader.capture.inputs.control.check()!
		layout := loader.pending[i]
		if layout.base == search.caller {
			return ImportModule{ imports_caller: true, files: source.files }
		}
		if layout.base in search.safe { continue }
		loader.module(layout)!
	}
	for layout in loader.pending { search.safe[layout.base] = true }
	return ImportModule{ files: source.files }
}

fn (search DirectoryImports) spellings() !SortedStrings {
	caller := search.caller
	mut capture := search.loader.capture
	mut roots := search.loader.paths.clone()
	mut ancestors := []string{}
	mut dir := caller
	for {
		listing := capture.known(dir) or { break }
		ancestors << dir
		if dir in roots || listing.entries.includes('v.mod') {
			roots << ancestors
			ancestors.clear()
		}
		parent := os.dir(dir)
		if parent == dir || listing.entries.includes('.v.mod.stop') { break }
		dir = parent
	}
	if caller !in roots { roots << caller }
	sort_unique(mut roots)
	mut paths := []string{}
	for root in roots {
		capture.import_paths(SourceRoot(root), mut paths)!
	}
	sort_unique(mut paths)
	return SortedStrings(paths)
}

fn (mut search DirectoryImports) exports(names SortedStrings) !ExportPaths {
	mut capture := search.loader.capture
	mut paths := names.clone()
	paths.sort_with_compare(fn (a &string, b &string) int {
		if a.len == b.len { return a.compare(*b) }
		return a.len - b.len
	})
	mut seen := map[string]bool{}
	mut files := map[string][]string{}
	for path in paths {
		capture.inputs.control.check()!
		dest := search.binding(path) or { continue }
		sources := capture.modules[dest] or { continue }
		key := os.join_path_single(dest, path.all_after_last('.'))
		if key in seen { continue }
		seen[key] = true
		for uri in sources.files { files[uri] << path }
	}
	return ExportPaths{files}
}

fn (mut c Capture) import_paths(root SourceRoot, mut paths []string) ! {
	mut dirs := c.import_directories(root)!
	for directory, _ in c.overlays {
		if !root.contains(directory) { continue }
		dirs << directory[root.len..].trim_left(os.path_separator)
	}
	for relative in dirs {
		parts := relative.split(os.path_separator)
		if !parts.all(it.is_identifier()) { continue }
		paths << parts.join('.')
	}
}

fn (mut c Capture) import_directories(root string) ![]string {
	if c.fs is Disk {
		if paths := Disk.source_directories(root) { return paths }
	}
	mut directories := []string{}
	mut seen := map[string]bool{}
	mut pending := ['']
	for pending.len > 0 {
		c.inputs.control.check()!
		relative := pending.pop()
		path := os.join_path(root, relative)
		dir := c.listing(path) or { continue }
		if dir.path in seen { continue }
		seen[dir.path] = true
		if dir.entries.any(it == 'v.mod' || c.config.accepts(it)) {
			directories << relative
		}
		for name in dir.entries {
			if !name.is_identifier() { continue }
			entry := dir.entry(name) or { continue }
			if entry.kind != .directory { continue }
			pending << os.join_path(relative, name)
		}
	}
	return directories
}

fn Disk.source_directories(root string) ?[]string {
	git := os.find_abs_path_of_executable('git') or { return none }
	mut process := os.new_process(git)
	defer { process.close() }
	mut command := ['-C', root, '-c', 'core.fsmonitor=false']
	command << ['ls-files', '-co', '--exclude-standard', '-z']
	command << ['--', '*.v', 'v.mod']
	process.set_args(command)
	process.set_redirect_stdio()
	process.run()
	output := process.stdout_slurp()
	process.wait()
	if process.code != 0 || output == '' { return none }
	mut dirs := map[string]bool{}
	for file in output.split('\0') { dirs[os.dir(file)] = true }
	return dirs.keys()
}

fn (path LocalPath) importable_from(caller string) bool {
	mut dir := string(path)
	for {
		parent := SourceRoot(os.dir(dir))
		if parent == dir || parent.contains(caller) { break }
		if os.file_name(dir) == 'internal' { return false }
		dir = parent
	}
	return true
}
