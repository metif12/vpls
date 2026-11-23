module host

import modules.lexer { FilterStream, SourceFilter }
import modules.project {
	BuildConfig,
	Disk,
	Discovery,
	DirectoryListing,
	Directory,
	LocalPath,
	FileSystem,
	SourceInputs,
	Workspace,
}
import os
import modules.task { Control }

@[noinit]
pub struct Workspaces {
	config BuildConfig @[required]
	roots  []string    @[required]
}

pub fn Workspaces.system() !Workspaces {
	config := BuildConfig.from_platform(os.user_os(), os.uname().machine)!
	mut compiler := os.getenv('VEXE')
	if compiler == '' {
		compiler = os.find_abs_path_of_executable('v') or { @VEXE }
	}
	vlib := os.join_path_single(os.dir(os.real_path(compiler)), 'vlib')
	mut roots := [vlib]
	modules := os.getenv_opt('VMODULES') or {
		os.join_path_single(os.home_dir(), '.vmodules')
	}
	for path in modules.split(os.path_delimiter) {
		if os.is_dir(path) {
			roots << path
		}
	}
	return Workspaces{config, roots}
}

pub fn (w Workspaces) canonical(uri string) !string {
	if !uri.starts_with('file:') {
		return uri
	}
	return LocalPath.from_uri(uri)!.canonical_uri()
}

pub fn (w Workspaces) files(uris []string) ![]string {
	fs := FileSystem(Disk{})
	mut roots := []string{cap: uris.len}
	for uri in uris {
		roots << LocalPath.from_uri(uri)!
	}
	return w.config.inventory(fs, ...roots)
}

pub fn (w Workspaces) select(uris []string) ![]string {
	fs := FileSystem(Disk{})
	mut files := []string{}
	for uri in uris {
		path := LocalPath.from_uri(uri)!
		if !os.exists(path) {
			continue
		}
		listing := DirectoryListing.read(fs, path)!
		files << listing.sources(w.config)!
	}
	return files
}

pub fn (w Workspaces) read(uri string) !string {
	return Disk{}.read(LocalPath.from_uri(uri)!)
}

pub fn (w Workspaces) filter(uri string, control Control,
	mut scratch []u8) !SourceFilter {
	path := LocalPath.from_uri(uri)!
	info := os.stat(path)!
	if info.get_filetype() != .regular {
		return error('expected a regular source file: ${path}')
	}
	mut file := os.open(path)!
	defer { file.close() }
	window := 64 * 1024
	capacity := int_max(8, int_min(int(info.size), window - 1) + 1)
	if scratch.len < capacity { scratch = []u8{len: capacity} }
	mut stream := ?&FilterStream(none)
	mut used := 0
	for {
		control.check()!
		count := Workspaces.read_chunk(file, mut scratch[used..])!
		used += count
		if count > 0 && used < scratch.len { continue }
		data := unsafe { reuse_data_as_string(scratch) }
		part := data.substr_unsafe(0, used)
		if count == 0 && stream == none {
			return SourceFilter.new(part, control)
		}
		mut next := stream or { &FilterStream{} }
		if count == 0 { return next.finish(part)! }
		end := next.consume(part)!
		stream = next
		used -= end
		copy(mut scratch, scratch[end..end + used])
	}
	return error('source read failed')
}

pub fn (w Workspaces) resolve(uris []string, inputs SourceInputs) ![]Workspace {
	fs := FileSystem(Disk{})
	builtin := fs.canonical(os.join_path_single(w.roots[0], 'builtin'))!
	implicit := [Directory{'builtin', builtin}]
	discovery := Discovery{fs, w.config, w.roots, inputs, implicit}
	return discovery.discover(uris)
}

fn Workspaces.read_chunk(file &os.File, mut buffer []u8) !int {
	return file.read(mut buffer) or {
		if err is os.Eof { return 0 }
		return err
	}
}
