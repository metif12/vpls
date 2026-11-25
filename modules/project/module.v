module project

import os
import modules.task { Control }

pub struct Module[T] {
pub:
	path  ModulePath
	files []T
}

struct ModuleLayout {
	base string
pub:
	subdirs []string
}

fn (l ModuleLayout) owner(path string) ModuleLayout {
	if l.contains(path) { return l }
	return ModuleLayout{ base: path }
}

fn (l ModuleLayout) contains(path string) bool {
	if path == l.base { return true }
	for root in l.subdirs {
		if path == root { return true }
		if !path.starts_with(root) { continue }
		suffix := path.substr_unsafe(root.len, path.len)
		sep := os.path_separator
		if root.ends_with(sep) || suffix.starts_with(sep) { return true }
	}
	return false
}

fn (l ModuleLayout) inventory(root DirectoryListing, config &BuildConfig,
	control Control) !SourceInventory {
	mut result := SourceInventory{ bounded: true, control: control }
	result.scan(root, config, root.path in l.subdirs)!
	for path in l.subdirs {
		if path in result.visited { continue }
		listing := DirectoryListing.at(root.fs, path)!
		if !listing.contains('v.mod') { result.scan(listing, config, true)! }
	}
	return result
}

@[noinit]
pub struct ResolvedModule {
	ModuleLayout
pub:
	targets []Directory
}

pub type ModulePath = ResolvedModule | string

pub fn (p ModulePath) identity() string {
	return match p {
		string { p }
		ResolvedModule { p.base }
	}
}

pub fn (p ModulePath) includes(directory string) bool {
	return match p {
		string { p == directory }
		ResolvedModule { p.contains(directory) }
	}
}

pub fn (p ModulePath) bind(modules map[string]int) !map[string]int {
	if p is string {
		return modules
	}
	resolved := p as ResolvedModule
	mut bindings := map[string]int{}
	for target in resolved.targets {
		id := modules[target.path] or {
			return error('unknown import target: ${target.path}')
		}
		bindings[target.module_path] = id
	}
	return bindings
}
