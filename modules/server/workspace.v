module server

import modules.analysis { Project, Projects }
import modules.lsp { FileEvent }
import modules.rpc { Fault, Payload }
import modules.project {
	CapturedSources,
	EntryPoints,
	LocalPath,
	Membership,
	Reachability,
	ModuleInputs,
	ModuleSet,
	WorkspaceGraph,
}
import modules.vfs { DiskChanges, FileId, View }

struct WorkspaceVersion {
	structure u64
	revision  u64
}

fn (d &Documents) workspace_version() WorkspaceVersion {
	return WorkspaceVersion{d.projects.structure, d.store.changes(0).revision}
}

fn (d &Documents) affects_open_documents(before WorkspaceVersion) bool {
	count := d.store.open_count()
	if count == 0 { return false }
	if before.structure != d.projects.structure { return true }
	for id in d.store.changes(before.revision) {
		if count > 1 || !d.store.is_open(id) { return true }
	}
	return false
}

struct WorkspaceCache {
	WorkspaceGraph
mut:
	version WorkspaceVersion
	warmed  int
}

fn (mut graph WorkspaceCache) validate(mut d Documents) !bool {
	if graph.version.structure != d.projects.structure { return false }
	changes := d.store.changes(graph.version.revision)
	if !changes.complete { return false }
	for id in changes {
		uri := d.store.uri(id)!
		opened := d.store.open_state_changed_since(id, graph.version.revision)
		if opened && d.folders.len == 0 { return false }
		previous := graph.headers[uri] or {
			if opened && graph.admits(uri) { return false }
			continue
		}
		view := d.store.view(id) or {
			if opened { return false }
			continue
		}
		if d.files.imports(view)!.paths != previous.paths { return false }
	}
	graph.version = d.workspace_version()
	return true
}

struct WorkspaceRead {
	graph &WorkspaceCache
	files CapturedSources
}

fn (mut d Documents) workspace() !WorkspaceRead {
	if mut cached := d.graph {
		if cached.validate(mut d)! { return WorkspaceRead{ graph: cached } }
	}
	entries := if d.folders.len > 0 {
		EntryPoints{ directories: d.folders.map(string(it.path)) }
	} else {
		uris := d.store.open_files().map(d.store.uri(it)!)
		EntryPoints{ files: uris }
	}
	input := d.workspace_source.resolve(entries, d.files.inputs())!
	graph := input.graph()!
	d.files.check()!
	cache := &WorkspaceCache{
		WorkspaceGraph: graph
		version:        d.workspace_version()
	}
	d.symbols.retain(graph.local)
	d.graph = cache
	return WorkspaceRead{cache, input.files}
}

fn (mut d Documents) project(initial View) !&Project {
	d.load_dependencies(initial) or {
		return Fault{.content_modified, err.msg()}
	}
	view := d.project_view(initial.id)!
	for id, _ in d.lost {
		if id !in d.projects.modules().owners { continue }
		d.synchronized(id)!
	}
	return d.projects.project(view) or {
		return Fault{.content_modified, err.msg()}
	}
}

fn (d &Documents) project_view(id FileId) !View {
	d.synchronized(id)!
	return d.store.view(id) or {
		return Fault{.content_modified, err.msg()}
	}
}

fn (mut d Documents) load_dependencies(view View) ! {
	if !d.projects.needs_discovery(view)! { return }
	membership := d.dependencies(view.uri)!
	if d.projects.install(membership) {
		d.tokens = TokenCache{ budget: d.tokens.budget, clock: d.tokens.clock }
	}
	d.projects.discovered(d.store.view(view.id)!)
}

fn (mut d Documents) dependencies(uri string) !Membership {
	if mut graph := d.graph {
		modules := graph.dependencies(uri) or { ModuleSet{} }
		if modules.len > 0 && graph.validate(mut d)! {
			inputs := d.bind(modules, {})!
			return Membership.from([inputs], graph.SourceSelection)
		}
	}
	entries := EntryPoints{ files: [uri] }
	loaded := d.workspace_source.resolve(entries, d.files.inputs())!
	membership := Membership.load(mut d.store, loaded)!
	d.files.seed(loaded.files)
	return membership
}

struct ModuleReach {
	uri       string
	direction Reachability
}

fn (mut d Documents) workspace_project(anchor string, base &Project,
	reach ?ModuleReach) !&Project {
	if focus := reach {
		file := d.store.id(focus.uri) or { FileId(-1) }
		local := focus.direction == .dependencies
		if local && base.source(file) != none { return base }
	}
	read := d.workspace()!
	if anchor !in read.graph.headers { return base }
	context := read.graph.context(anchor) or {
		return Fault{.request_failed, 'ambiguous module build context'}
	}
	modules := if focus := reach {
		context.reachable(focus.uri, focus.direction) or { return base }
	} else {
		context.modules
	}
	return read.project(modules, base, mut d)
}

fn (read &WorkspaceRead) project(modules ModuleSet, base &Project,
	mut d Documents) !&Project {
	inputs := d.bind(modules, read.files)!
	return d.projects.workspace(inputs, base)
}

fn (mut d Documents) bind(modules ModuleSet, sources CapturedSources) !ModuleInputs {
	mut disk := DiskChanges{}
	for group in modules {
		for uri in group.files {
			d.files.check()!
			id := d.store.id(uri) or { FileId(-1) }
			d.synchronized(id)!
			if d.store.disk(id) != none || uri in disk { continue }
			file := sources[uri] or { project.CapturedFile{} }
			if file.disk == none && d.store.is_open(id) { continue }
			disk[uri] = file.disk or { d.workspace_source.read(uri)! }
		}
	}
	d.files.check()!
	d.store.update_disk(disk)!
	d.files.seed(sources)
	return modules.inputs(d.store)
}

fn (mut d Documents) change_folders(payload Payload) ! {
	params := payload.decode[lsp.DidChangeWorkspaceFoldersParams]()!
	added := params.event.added.map(it.uri)
	removed := params.event.removed.map(it.uri)
	change := d.folders.update(added, removed)!
	if change.after == d.folders { return }
	d.store.retain_disk(change)
	d.symbols.retain(change)
	d.projects.retain_open()
	d.folders = change.after
	d.graph = none
	d.projects.structure++
}

fn (mut d Documents) watched_files(payload Payload) ! {
	params := payload.decode[lsp.DidChangeWatchedFilesParams]()!
	d.refresh_workspace(params.events()!)!
}

fn (mut d Documents) refresh_workspace(events []FileEvent) ! {
	mut touched := map[string]lsp.FileChangeType{}
	mut topology := false
	for event in events {
		path := LocalPath.from_uri(event.uri)!
		manifest := path.is_manifest()
		if !manifest && !path.ends_with('.v') { continue }
		uri := d.workspace_source.canonical(event.uri)!
		touched[uri] = event.kind
		topology = topology || manifest || event.kind != .changed
	}
	mut changes := DiskChanges{}
	for uri, kind in touched {
		if kind == .deleted {
			changes[uri] = none
		} else if d.store.loaded(uri) != none {
			changes[uri] = d.workspace_source.read(uri)!
		} else if graph := d.graph {
			topology = topology || uri in graph.headers
		}
	}
	d.store.update_disk(changes)!
	for uri, _ in touched { d.symbols.remove(uri) }
	if topology {
		d.projects.structure++
		return
	}
	mut graph := d.graph or { return }
	for uri, _ in touched {
		if uri !in graph.headers { continue }
		graph.warmed = 0
		break
	}
}
