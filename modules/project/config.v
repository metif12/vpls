module project

import modules.ast { RunMode }
import v.pref
import os

@[noinit]
pub struct BuildConfig {
	os   string @[required]
	arch string @[required]
}

pub fn BuildConfig.from_platform(system string, machine string) !BuildConfig {
	target := match system {
		'android_outside_termux' { 'android' }
		else { system }
	}
	if target != 'plan9' && pref.directive_target_os(target) == none {
		return error('unsupported platform: ${system}')
	}
	arch := pref.arch_from_string(machine) or {
		return error('unsupported architecture: ${machine}')
	}
	return BuildConfig{pref.normalized_os(target), arch}
}

fn (c &BuildConfig) suffix(file string, start int, end int) ?(int, bool) {
	for pos in start .. end {
		if file[pos] !in [`_`, `.`] { continue }
		name := file.substr_unsafe(pos + 1, end)
		system := if file[pos] == `_` { c.os_matches(name) } else { none }
		if accepted := system { return pos, accepted }
		arch := pref.arch_from_string(name) or { continue }
		if arch != c.arch { return pos, false }
	}
	return none
}

fn (c &BuildConfig) os_matches(name string) ?bool {
	return match name {
		'android' { c.os in ['android', 'termux'] }
		'android_outside_termux' { c.os == 'android' }
		'plan9' { c.os == name }
		'bsd', 'nix' { pref.os_is_target_of(c.os, name) }
		else { c.os == pref.directive_target_os(name)? }
	}
}

const define_suffixes = ['_notd_', '_d_']!

fn (c &BuildConfig) accepts(file string) bool {
	if !file.ends_with('.v') || file.contains('_test.') { return false }
	if file.ends_with('.js.v') || file.ends_with('.wasm.v') { return false }
	if file.ends_with('.native.v') { return false }
	for marker in define_suffixes {
		if file.contains(marker) { return marker == '_notd_' }
	}
	mut start := 0
	for {
		end := file.index_after_('.', start + 1)
		if end < 0 { break }
		part := start
		start = end
		_, accepted := c.suffix(file, part, end) or { continue }
		if !accepted { return false }
	}
	return true
}

fn (c &BuildConfig) select_defaults(mut files []EntryPath) {
	if !files.any(it.name.contains('_default.')) { return }
	mut overrides := map[string]bool{}
	for input in files {
		file := input.name
		if define_suffixes.any(file.contains(it)) { continue }
		stem := input.stem()
		start := int_max(0, stem.last_index_u8(`.`))
		pos, _ := c.suffix(file, start, stem.len) or { continue }
		if file[pos] != `_` { continue }
		overrides[stem.substr_unsafe(0, pos)] = true
	}
	mut count := 0
	for input in files {
		stem := input.stem()
		fallback := stem.ends_with('_default')
		if fallback && stem.substr_unsafe(0, stem.len - 8) in overrides {
			continue
		}
		files[count] = input
		count++
	}
	files.trim(count)
}

pub struct BuildEnvironment {
pub:
	fs     FileSystem  @[required]
	config BuildConfig @[required]
	roots  []string    @[required]
}

pub fn (source &BuildEnvironment) run_file(uri string) !RunFile {
	c := source.config
	path := LocalPath.from_uri(uri)!
	file := os.file_name(path)
	regular := c.accepts(file)
	if regular && !file.contains('_default.') {
		return RunFile{path, .program}
	}
	target := pref.Target{ os: c.os, arch: c.arch }
	test := pref.is_test_file_for_platform(file, 'c', target)
	if !test && !regular {
		return error('file is excluded from the current build')
	}
	directory := DirectoryListing.read(source.fs, os.dir(path))!
	mut selected := directory.scan(c, false)!
	c.select_defaults(mut selected.files)
	for entry in selected.files {
		member := entry.resolve(source.fs) or { continue }
		if member != path { continue }
		if test { return error('test file is also a regular module source') }
		return RunFile{path, .program}
	}
	if test { return RunFile{path, .test} }
	return error('entry point is excluded from this module')
}

pub struct CompilerInvocation {
pub:
	cwd  string
	args []string
}

@[noinit]
pub struct RunFile {
pub:
	path LocalPath
	mode RunMode
}

pub fn (f RunFile) invocation(name string) CompilerInvocation {
	args := match f.mode {
		.program { ['run', '.'] }
		.test { ['-run-only', name, string(f.path)] }
	}
	return CompilerInvocation{os.dir(f.path), args}
}
