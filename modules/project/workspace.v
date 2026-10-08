module project

@[noinit]
pub struct Workspace {
	modules  []Module[string]  @[required]
	contents map[string]string @[required]
}

pub fn Workspace.read(fs FileSystem, config &BuildConfig,
	directories []Directory) !Workspace {
	mut modules := []Module[string]{cap: directories.len}
	mut contents := map[string]string{}
	mut paths := map[string]bool{}
	mut roots := map[string]bool{}
	for directory in directories {
		root := directory.resolve(fs, mut paths, mut roots)!
		files := Directory.read(fs, config, root, mut contents)!
		modules << Module[string]{directory.module_path, files}
	}
	return Workspace{ modules: modules, contents: contents }
}

fn (w &Workspace) merge(mut contents map[string]string) ! {
	for uri, content in w.contents {
		previous := contents[uri] or { content }
		if previous != content { return error('conflicting source: ${uri}') }
		contents[uri] = content
	}
}

pub fn (w &Workspace) dependencies() []Dependency {
	mut dependencies := []Dependency{}
	for module_input in w.modules {
		path := module_input.path
		if path is ResolvedModule { dependencies << path.dependencies }
	}
	return dependencies
}
