module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project { BuildConfig, Directory, Disk, Module, Workspace }
import modules.testkit.projectmodel { Model }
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
		count, found := Campaign.workspace_directory(path, config)!
		files += count
		links += found
		println('directory\t${path}\t${count}\t${found}')
	}
	println('directories=${paths.len}; files=${files}; links=${links}')
}

fn Campaign.workspace_directory(path string, config BuildConfig) !(int, int) {
	directories := [Directory{'corpus', path}]
	loaded := Workspace.read(Disk{}, config, directories)!
	mut store := Store.new()
	membership := loaded.install(mut store, none)!
	files := membership.modules[0].files
	if files.len == 0 {
		return 0, 0
	}
	mut sources := []Source{cap: files.len}
	for id in files {
		view := store.view(id)!
		mut registry := Registry.new(id)
		sources << File.new(view.text)!.source(view, mut registry)!
	}
	view := sources[0].view
	input := Module[Source]{'corpus', sources}
	snapshot := Project.new(view.revision, [input])!
	model := Model{snapshot}
	mut links := 0
	for source in sources {
		links += model.verify(source)
	}
	loaded.install(mut store, membership)!
	assert store.view(view.id)! == view
	return files.len, links
}
