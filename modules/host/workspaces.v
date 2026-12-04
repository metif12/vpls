module host

import modules.project {
	BuildConfig,
	BuildEnvironment,
	Disk,
	Discovery,
	Directory,
	LocalPath,
	SourceInputs,
	EntryPoints,
	Workspace,
}
import os

@[noinit]
pub struct Workspaces {
	BuildEnvironment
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
	source := BuildEnvironment{Disk{}, config, roots}
	return Workspaces{source}
}

pub fn (w &Workspaces) canonical(uri string) !string {
	if !uri.starts_with('file:') {
		return uri
	}
	return LocalPath.from_uri(uri)!.canonical_uri()
}

pub fn (w &Workspaces) read(uri string) !string {
	return w.fs.read(LocalPath.from_uri(uri)!)
}

pub fn (w &Workspaces) resolve(entries EntryPoints, inputs SourceInputs) !Workspace {
	path := os.join_path_single(w.roots[0], 'builtin')
	builtin := w.fs.canonical(path)!
	implicit := [Directory{'builtin', builtin}]
	discovery := Discovery{w.BuildEnvironment, inputs, implicit}
	return discovery.discover(entries)
}
