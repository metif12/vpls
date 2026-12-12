module project

import modules.ast { BuildGuard, RunMode }
import v.pref { Target }
import os

@[noinit]
pub struct BuildConfig {
	target pref.Target @[required]
}

pub fn BuildConfig.from_platform(system string, machine string) !BuildConfig {
	name := match system {
		'android_outside_termux' { 'android' }
		else { system }
	}
	platform := pref.target_from(name, machine) or {
		if name != 'plan9' { return err }
		base := pref.target_from('linux', machine)!
		pref.Target{ ...base, os: name }
	}
	return BuildConfig{platform}
}

pub type BuildConditions = map[string]bool

fn (mut c BuildConditions) evaluate(guard BuildGuard, target Target) ?bool {
	if guard == '' { return true }
	if active := c[guard] { return active }
	options := pref.Preferences{ target: target, vroot: '', vexe: '' }
	mut values := []bool{cap: guard.count(' ') + 1}
	mut end := guard.len
	for end > 0 {
		start := guard.substr_unsafe(0, end).last_index_u8(` `) + 1
		op := guard.substr_unsafe(start, end)
		end = start - 1
		if op !in ['!', '&&', '||'] {
			values << BuildConditions.flag(op, &options)?
			continue
		}
		if values.len == 0 { return none }
		left := values.pop()
		if op == '!' {
			values << !left
			continue
		}
		if values.len == 0 { return none }
		right := values.pop()
		values << if op == '&&' { left && right } else { left || right }
	}
	active := values.all(it)
	c[guard] = active
	return active
}

fn BuildConditions.flag(name string, options &pref.Preferences) ?bool {
	if name == ast.unresolved_guard { return none }
	if name.ends_with('?') {
		flag := name.substr_unsafe(0, name.len - 1)
		return pref.comptime_optional_flag_value(options, flag)
	}
	if name == 'true' || name == options.target.os { return true }
	return pref.comptime_flag_value(options, name)
}

fn (c &BuildConfig) suffix(file string, start int, end int) ?(int, bool) {
	for pos in start .. end {
		if file[pos] !in [`_`, `.`] { continue }
		name := file.substr_unsafe(pos + 1, end)
		system := if file[pos] == `_` { c.os_matches(name) } else { none }
		if accepted := system { return pos, accepted }
		arch := pref.arch_from_string(name) or { continue }
		if arch != c.target.arch { return pos, false }
	}
	return none
}

fn (c &BuildConfig) os_matches(name string) ?bool {
	return match name {
		'android' { c.target.os in ['android', 'termux'] }
		'android_outside_termux' { c.target.os == 'android' }
		'plan9' { c.target.os == name }
		'bsd', 'nix' { pref.os_is_target_of(c.target.os, name) }
		else { c.target.os == pref.directive_target_os(name)? }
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

pub fn (source &Discovery) run_file(uri string) !RunFile {
	c := source.config
	path := LocalPath.from_uri(uri)!
	file := os.file_name(path)
	regular := c.accepts(file)
	if regular && !file.contains('_default.') {
		return RunFile{path, .program}
	}
	test := pref.is_test_file_for_platform(file, 'c', c.target)
	if !test && !regular {
		return error('file is excluded from the current build')
	}
	directory := DirectoryListing.read(source.fs, os.dir(path))!
	mut scan := SourceScan{ config: c }
	mut selected := scan.files(directory)!
	c.select_defaults(mut selected)
	for entry in selected {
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
