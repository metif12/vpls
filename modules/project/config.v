module project

@[params]
pub struct BuildOptions {
pub:
	backend Backend = .c
	defines []string
	kind    SourceKind = .library
}

@[noinit]
pub struct BuildConfig {
	platforms []Suffix        @[required]
	excluded  []string        @[required]
	defines   map[string]bool @[required]
	extension string          @[required]
	kind      SourceKind      @[required]
}

struct Suffix {
	marker  string
	enabled bool
}

const backend_extensions = ['.c.v', '.js.v', '.native.v', '.wasm.v']
const define_suffixes = ['_notd_', '_d_']

pub fn BuildConfig.new(target OperatingSystem, arch Architecture,
	options BuildOptions) BuildConfig {
	mut defines := map[string]bool{}
	for name in options.defines {
		defines[name] = true
	}
	return BuildConfig{
		platforms: target.platform_rules()
		excluded:  arch.markers()
		defines:   defines
		extension: '.${options.backend}.v'
		kind:      options.kind
	}
}

pub fn (c &BuildConfig) select[T](entries []T) []string {
	$if T !is string && T !is Entry {
		$compile_error('expected file names or directory entries')
	}
	mut selected := []string{len: entries.len}
	mut count := 0
	for entry in entries {
		file := $if T is string { Entry{entry, .file} } $else { entry }
		if file.kind !in [.file, .link] { continue }
		if !c.accepts(file.name) { continue }
		selected[count] = file.name
		count++
	}
	selected.trim(count)
	if selected.len < 2 { return selected }
	if selected.any(it.contains('_default.')) {
		c.select_defaults(mut selected)
	}
	selected.sort()
	return selected
}

fn (c &BuildConfig) select_defaults(mut files []string) {
	mut overrides := map[string]bool{}
	for file in files {
		name := FileName.new(file, c.extension)
		base := name.override(c) or { continue }
		overrides[base] = true
	}
	mut count := 0
	for file in files {
		name := FileName.new(file, c.extension)
		keep := !name.shadowed(overrides)
		files[count] = file
		count += int(keep)
	}
	files.trim(count)
}

fn (c &BuildConfig) accepts(file string) bool {
	if !file.ends_with('.v') {
		return false
	}
	test := file.contains('_test.')
	if test != (c.kind == .test) {
		return false
	}
	probe := if test { file.replace('_test.', '.') } else { file }
	backend := backend_extensions.any(probe.ends_with(it))
	if backend && !probe.ends_with(c.extension) {
		return false
	}
	name := FileName.new(probe, c.extension)
	for marker in define_suffixes {
		offset := probe.index(marker) or { continue }
		defined := name.defined(offset + marker.len, c.defines)
		return defined == (marker == '_d_')
	}
	if c.excluded.any(probe.contains(it)) {
		return false
	}
	mut dot := probe.index_u8(`.`)
	mut allowed := true
	for allowed && dot >= 0 {
		end := dot + 1
		dot = probe.index_after_('.', end)
		rule := c.suffix_at(probe, end) or { continue }
		allowed = rule.enabled
	}
	return allowed
}

fn (c &BuildConfig) suffix_at(file string, end int) ?Suffix {
	mut slot := 0
	mut found := false
	for !found && slot < c.platforms.len {
		found = c.platforms[slot].matches(file, end)
		slot++
	}
	if !found {
		return none
	}
	return c.platforms[slot - 1]
}
