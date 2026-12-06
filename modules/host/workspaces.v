module host

import modules.project {
	BuildConfig,
	Disk,
	Discovery,
	Directory,
	LocalPath,
}
import os

@[noinit]
pub struct Workspaces {
	Discovery
}

fn Workspaces.load(selected ?Library) !Workspaces {
	config := BuildConfig.from_platform(os.user_os(), os.uname().machine)!
	mut roots := []string{}
	mut implicit := []Directory{}
	if library := selected {
		roots << string(library)
		builtin := os.join_path_single(library, 'builtin')
		if os.is_dir(builtin) {
			implicit << Directory{'builtin', os.real_path(builtin)}
		}
	}
	modules := os.getenv_opt('VMODULES') or {
		os.join_path_single(os.home_dir(), '.vmodules')
	}
	for path in modules.split(os.path_delimiter) {
		root := os.expand_tilde_to_home(path)
		if root == '' || !os.is_dir(root) { continue }
		roots << root
	}
	env := Discovery.new(Disk{}, config, roots)!
	workspace := Discovery{ ...env, implicit: implicit }
	return Workspaces{workspace}
}

pub fn (w &Workspaces) read(uri string) !string {
	return w.fs.read(LocalPath.from_uri(uri)!)
}

pub fn (w &Workspaces) canonical(uri string) !string {
	if !uri.starts_with('file:') {
		return uri
	}
	return LocalPath.from_uri(uri)!.canonical_uri()
}
