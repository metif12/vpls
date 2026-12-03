module main

import modules.analysis { Project, Source }
import modules.project {
	BuildConfig,
	Disk,
	Module,
	Membership,
	Discovery,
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
	config := BuildConfig.from_platform('linux', 'amd64')!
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
	fs := Disk{}
	search := []string{}
	loaded_input := Discovery{ fs: fs, config: config, roots: search }
	loaded := loaded_input.discover(directories: [path])!
	mut store := &Store{}
	membership := Membership.load(mut store, loaded)!
	files := membership.modules[0].files
	if files.len == 0 {
		return 0, 0
	}
	sources := Campaign.sources(store, files)!
	view := sources[0].view
	input := Module[analysis.Source]{'corpus', sources}
	snapshot := Project.new(view.revision, [input], none)!
	model := ProjectModel{snapshot}
	mut links := 0
	for source in sources {
		links += model.verify(source)
	}
	Membership.load(mut store, loaded)!
	assert store.view(view.id)! == view
	return files.len, links
}
