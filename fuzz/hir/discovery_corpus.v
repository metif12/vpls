module main

import modules.analysis { File, Project, Source }
import modules.hir { Registry }
import modules.project {
	BuildConfig,
	Disk,
	Module,
	Search,
	WorkspaceSet,
}
import modules.testkit.semantic { ProjectModel }
import modules.vfs { FileId, Store }

fn Campaign.discovery_corpus(args []string) ! {
	if args.len < 1 {
		return error('expected entry directory and optional search roots')
	}
	path := args[0]
	roots := args[1..]
	config := BuildConfig.new(.linux, .amd64)
	search := Search.read(Disk{}, path, roots)!
	workspace := search.discover(Disk{}, config, path)!
	mut store := Store.new()
	workspace_set := WorkspaceSet.new(workspace)!
	membership := workspace_set.install(mut store, project.empty_membership)!
	mut inputs := []Module[Source]{cap: membership.modules.len}
	mut revision := u64(0)
	for input in membership.modules {
		sources := Campaign.sources(store, input.files)!
		inputs << Module[Source]{input.path, sources}
		first := sources[0] or { continue }
		revision = first.view.revision
	}
	snapshot := Project.new(revision, inputs)!
	model := ProjectModel{snapshot}
	workspace_set.install(mut store, membership)!
	mut links := 0
	for id, _ in membership.owners {
		source := snapshot.source(id) or { return error('missing source') }
		assert store.view(id)! == source.view
		links += model.verify(source)
	}
	dependencies := workspace.dependencies()
	for edge in dependencies {
		println('${edge.importer}\t${edge.path}\t${edge.location}')
	}
	count := membership.owners.len
	missing := dependencies.filter(it.location is project.Missing)
	println('modules=${inputs.len}; files=${count}; links=${links}')
	println('edges=${dependencies.len}; missing=${missing.len}')
}

fn Campaign.sources(store &Store, files []FileId) ![]Source {
	mut sources := []Source{cap: files.len}
	for id in files {
		view := store.view(id)!
		mut registry := Registry.new(id)
		sources << File.new(view.text)!.source(view, mut registry)!
	}
	return sources
}
