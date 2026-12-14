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
	mut dir := LocalPath(caller)
	for {
		listing := capture.known(dir) or { break }
		ancestors << dir
		if dir in roots || listing.entries.includes('v.mod') {
			roots << ancestors
			ancestors.clear()
		}
		if listing.entries.includes('.v.mod.stop') { break }
		dir = dir.parent() or { break }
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
