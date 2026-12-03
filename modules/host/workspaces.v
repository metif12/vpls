module host

import modules.project {
	BuildConfig,
	Disk,
	Discovery,
	Directory,
	LocalPath,
	FileSystem,
	SourceInputs,
	EntryPoints,
	Workspace,
}
import os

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

pub fn (w Workspaces) read(uri string) !string {
	return Disk{}.read(LocalPath.from_uri(uri)!)
}

pub fn (w Workspaces) resolve(entries EntryPoints, inputs SourceInputs) !Workspace {
	fs := FileSystem(Disk{})
	builtin := fs.canonical(os.join_path_single(w.roots[0], 'builtin'))!
	implicit := [Directory{'builtin', builtin}]
	discovery := Discovery{fs, w.config, w.roots, inputs, implicit}
	return discovery.discover(entries)
}
