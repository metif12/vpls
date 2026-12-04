module project

import os
import modules.ast { ImportSummary }

pub interface ImportHeaders {
	header(uri string) ?&ImportSummary
}

pub struct ImportInputs {
	SourceInputs
pub:
	headers ImportHeaders
}

pub struct ImportTarget {
pub:
	path string
	uri  string
}

pub struct ImportPaths {
pub mut:
	files map[string][]string
}

pub interface ImportLookup {
mut:
	paths() !ImportPaths
	allows(target ImportTarget) !bool
}

pub fn (paths ImportPaths) paths() !ImportPaths {
	return paths
}

pub fn (paths ImportPaths) allows(target ImportTarget) !bool {
	return target.path in paths.files[target.uri]
}

struct DirectoryImports {
	caller string
	loader &Loader
mut:
	safe map[string]bool
}

pub fn (env BuildEnvironment) imports(uri string,
	inputs ImportInputs) !ImportLookup {
	if !uri.starts_with('file:') { return ImportPaths{} }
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

fn (mut search DirectoryImports) allows(target ImportTarget) !bool {
	mut loader := search.loader
	loader.pending.clear()
	loader.scheduled.clear()
	dest := loader.resolve(search.caller, target.path)!
	inventory := loader.capture.modules[dest] or { return false }
	if target.uri !in inventory.files { return false }
	for i := 0; i < loader.pending.len; i++ {
		loader.capture.inputs.control.check()!
		layout := loader.pending[i]
		if layout.base == search.caller { return false }
		if layout.base in search.safe { continue }
		loader.module(layout)!
	}
	for layout in loader.pending { search.safe[layout.base] = true }
	return true
}

fn (mut search DirectoryImports) paths() !ImportPaths {
	mut loader := search.loader
	caller := search.caller
	mut capture := loader.capture
	mut roots := loader.paths.clone()
	if caller !in roots { roots << caller }
	mut paths := []string{}
	for root in roots {
		capture.import_paths(SourceRoot(root), mut paths)!
	}
	paths.sort_with_compare(fn (a &string, b &string) int {
		if a.len == b.len { return a.compare(*b) }
		return a.len - b.len
	})
	mut sources := ImportPaths{}
	mut seen := { caller: true }
	for i, path in paths {
		capture.inputs.control.check()!
		if i > 0 && paths[i - 1] == path { continue }
		target := loader.resolve(caller, path) or { continue }
		if target == '' || target in seen { continue }
		if !LocalPath(target).importable_from(caller) { continue }
		seen[target] = true
		inventory := capture.modules[target] or { continue }
		for uri in inventory.files { sources.files[uri] << path }
	}
	return sources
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
