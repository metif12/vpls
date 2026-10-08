module main

import modules.analysis { Project, Source }
import modules.project {
	BuildConfig,
	Directory,
	Disk,
	Module,
	Workspace,
	WorkspaceSet,
}
import modules.testkit.semantic { ProjectModel }
import modules.vfs { Store }
import os

fn Campaign.workspace_corpus(directory string) ! {
	mut parents := map[string]bool{}
	for path in os.walk_ext(directory, '.v') {
		parents[os.dir(path)] = true
	}
	if parents.len == 0 {
		return error('corpus contains no V sources')
	}
	mut paths := parents.keys()
	paths.sort()
	config := BuildConfig.new(.linux, .amd64)
	mut files := 0
	mut links := 0
	for path in paths {
		count, found := Campaign.check_module(path, config)!
		files += count
		links += found
		println('directory\t${path}\t${count}\t${found}')
	}
	println('directories=${paths.len}; files=${files}; links=${links}')
}

fn Campaign.check_module(path string, config BuildConfig) !(int, int) {
	directories := [Directory{'corpus', path}]
	loaded := Workspace.read(Disk{}, config, directories)!
	mut store := Store.new()
	loaded_set := WorkspaceSet.new(loaded)!
	membership := loaded_set.install(mut store, project.empty_membership)!
	files := membership.groups[0].modules[0].files
	if files.len == 0 {
		return 0, 0
	}
	sources := Campaign.sources(store, files)!
	view := sources[0].view
	input := Module[Source]{'corpus', sources}
	snapshot := Project.new(view.revision, [input])!
	model := ProjectModel{snapshot}
	mut links := 0
	for source in sources {
		links += model.verify(source)
	}
	loaded_set.install(mut store, membership)!
	assert store.view(view.id)! == view
	return files.len, links
}
