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
import modules.vfs { FileId, Store }

fn Campaign.discovery_corpus(args []string) ! {
	if args.len < 1 {
		return error('expected entry directory and optional search roots')
	}
	path := args[0]
	config := BuildConfig.from_platform('linux', 'amd64')!
	discovery := Discovery{ fs: Disk{}, config: config, roots: args[1..] }
	workspace := discovery.discover(directories: [path])!
	mut store := &Store{}
	membership := Membership.load(mut store, workspace)!
	mut inputs := []Module[analysis.Source]{cap: membership.modules.len}
	mut revision := u64(0)
	for input in membership.modules {
		sources := Campaign.sources(store, input.files)!
		inputs << Module[analysis.Source]{input.path, sources}
		first := sources[0] or { continue }
		revision = first.view.revision
	}
	snapshot := Project.new(revision, inputs, none)!
	model := ProjectModel{snapshot}
	Membership.load(mut store, workspace)!
	mut links := 0
	for id, _ in membership.owners {
		source := snapshot.source(id) or { return error('missing source') }
		assert store.view(id)! == source.view
		links += model.verify(source)
	}
	for input in membership.modules {
		resolved := input.path as project.ResolvedModule
		println('${resolved.targets}')
	}
	count := membership.owners.len
	println('modules=${inputs.len}; files=${count}; links=${links}')
}

fn Campaign.sources(store &Store, files []FileId) ![]analysis.Source {
	mut sources := []analysis.Source{cap: files.len}
	mut registry := analysis.Files.new(store)
	for id in files {
		view := store.view(id)!
		sources << registry.source(view)!
	}
	return sources
}
