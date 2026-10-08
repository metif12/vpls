module host

import modules.project { BuildConfig, Disk, FileSystem, Search, Workspace }
import net.urllib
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
		if os.is_dir(path) { roots << path }
	}
	return Workspaces{config, roots}
}

pub fn (w Workspaces) load(uris []string) ![]Workspace {
	fs := FileSystem(Disk{})
	mut loaded := []Workspace{cap: uris.len}
	mut seen := map[string]bool{}
	for uri in uris {
		root := Workspaces.path(uri)!
		canonical := fs.canonical(root)!
		if canonical in seen { continue }
		seen[canonical] = true
		search := Search.read(fs, canonical, w.roots)!
		loaded << search.capture(fs, w.config, canonical)!
	}
	return loaded
}

fn Workspaces.path(uri string) !string {
	url := urllib.parse(uri)!
	local := url.host == '' || url.host == 'localhost'
	credentials := if user := url.user {
		user.username != '' || user.password_set
	} else {
		false
	}
	plain := url.raw_query == '' && url.fragment == '' && !url.force_query
	if credentials { return error('workspace URI cannot contain credentials') }
	if url.scheme != 'file' || !local || !plain {
		return error('expected a local file workspace URI: ${uri}')
	}
	if !os.is_abs_path(url.path) || url.path.contains_u8(0) {
		return error('expected an absolute workspace path: ${uri}')
	}
	return os.norm_path(url.path)
}
