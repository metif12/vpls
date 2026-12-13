module project

import os
import strings
import v.pref
import modules.ast { ImportSummary }
import modules.task { Control }
import modules.task.process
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
	ModuleSite
mut:
	safe map[string]bool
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

fn (mut search DirectoryImports) binding(path string) !ModuleLayout {
	caller := search.layout.base
	dest := search.loader.resolve(caller, path)!
	if dest.base == '' || dest.base == caller { return ModuleLayout{} }
	if !LocalPath(dest.base).importable_from(caller) { return ModuleLayout{} }
	return dest
}

fn (mut search DirectoryImports) resolve(path string) !ImportModule {
	dest := search.binding(path)!
	mut source := search.loader.capture.modules[dest.base] or {
		return ImportModule{}
	}
	header := source.header(mut search.loader.capture)!
	if header.module_name != path.all_after_last('.') { return ImportModule{} }
	return ImportModule{search.reaches_caller(dest)!, source.files}
}

fn (mut search DirectoryImports) reaches_caller(dest ModuleLayout) !bool {
	if dest.base in search.safe { return false }
	mut loader := search.loader
	mut pending := [dest]
	mut visited := {
		dest.base: true
	}
	for i := 0; i < pending.len; i++ {
		loader.capture.inputs.control.poll(0)!
		root := pending[i].base
		mut source := loader.capture.inventory(pending[i])!
		imports := source.header(mut loader.capture)!.paths
		for edge in imports {
			target := loader.resolve(root, edge.path)!
			base := target.base
			if base == search.layout.base { return true }
			if base == '' || base in visited || base in search.safe { continue }
			visited[base] = true
			pending << target
		}
	}
	for base, _ in visited { search.safe[base] = true }
	return false
}

fn (search DirectoryImports) spellings() !SortedStrings {
	caller := search.layout.base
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
	paths.sort_with_compare(fn (left &string, right &string) int {
		if left.len == right.len { return left.compare(*right) }
		return left.len - right.len
	})
	mut seen := map[string]bool{}
	mut files := map[string][]string{}
	for path in paths {
		capture.inputs.control.poll(0)!
		dest := search.binding(path) or { continue }
		sources := capture.modules[dest.base] or { continue }
		key := os.join_path_single(dest.base, path.all_after_last('.'))
		if key in seen { continue }
		seen[key] = true
		for uri in sources.files { files[uri] << path }
	}
	return ExportPaths{files}
}

fn (mut c Capture) import_paths(root SourceRoot, mut paths []string) ! {
	for relative in c.directories_in(root, .imports)! {
		parts := relative.split(os.path_separator)
		if !parts.all(it.is_identifier()) { continue }
		paths << parts.join('.')
	}
}

enum DirectoryScope {
	imports
	workspace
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
		if dir.entries.any(it == 'v.mod' || it.ends_with('.v')) {
			directories << relative
		}
		for name in dir.entries {
			if name.starts_with('.') { continue }
			if scope == .imports && !name.is_identifier() { continue }
			entry := dir.entry(name) or { continue }
			if entry.kind != .directory { continue }
			pending << os.join_path(relative, name)
		}
	}
	return directories
}

struct GitDirectories {
mut:
	dirs    map[string]bool
	pending strings.Builder
}

fn GitDirectories.read(root string, control Control) ?[]string {
	git := os.find_abs_path_of_executable('git') or { return none }
	mut args := ['-C', root, '-c', 'core.fsmonitor=false']
	args << ['ls-files', '-co', '--exclude-standard', '-z']
	args << ['--', '*.v', 'v.mod']
	command := process.Command{ program: git, args: args }
	mut found := GitDirectories{}
	command.run(control, found.collect) or { return none }
	if found.pending.len > 0 || found.dirs.len == 0 { return none }
	return found.dirs.keys()
}

fn (mut found GitDirectories) collect(chunk string) {
	mut rest := chunk
	for rest.len > 0 {
		end := rest.index_u8(0)
		if end < 0 {
			found.pending.write_string(rest)
			return
		}
		mut file := rest.substr_unsafe(0, end)
		if found.pending.len > 0 {
			found.pending.write_string(file)
			file = found.pending.str()
		}
		slash := file.last_index_u8(`/`)
		dir := if slash < 0 { '.' } else { file.substr_unsafe(0, slash) }
		found.dirs[dir] = true
		rest = rest.substr_unsafe(end + 1, rest.len)
	}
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
