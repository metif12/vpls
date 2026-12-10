module server

import modules.analysis { Project, Projects }
import modules.lsp { FileEvent }
import modules.rpc { Fault, Payload }
import modules.sequence { lower_bound }
import modules.project {
	CapturedSources,
	WorkspaceInputs,
	LocalPath,
	Membership,
	Reachability,
	ModuleGraph,
	ModuleSet,
	Workspace,
	WorkspaceGraph,
}
import modules.vfs { ChangedUris, DiskChanges, FileId, View }

struct WorkspaceVersion {
	structure u64
	revision  u64
}

fn (d &Documents) workspace_version() WorkspaceVersion {
	return WorkspaceVersion{d.projects.structure, d.store.visible_revision()}
}

fn (d &Documents) refresh_scope(before WorkspaceVersion) ?RefreshScope {
	if before == d.workspace_version() { return none }
	count := d.store.open_count()
	if count == 0 { return .workspace }
	if before.structure != d.projects.structure { return .document }
	for id in d.store.changes(before.revision) {
		if count > 1 || !d.store.is_open(id) { return .document }
	}
	return .workspace
}

fn (d &Documents) needs_warmup(version WorkspaceVersion) bool {
	if d.folders.len == 0 { return false }
	graph := d.graph or { return true }
	return graph.version != version || graph.warmed < graph.local.len
}

struct WorkspaceCache {
	WorkspaceGraph
mut:
	version WorkspaceVersion
	warmed  int
}

fn (mut graph WorkspaceCache) validate(mut documents Documents) !bool {
	current := documents.workspace_version()
	if graph.version == current { return true }
	if graph.version.structure != current.structure { return false }
	revision := graph.version.revision
	store := documents.store
	changes := store.changes(revision)
	if !changes.complete { return false }
	for id in changes {
		uri := store.uri(id)!
		opened := store.open_state_changed_since(id, revision)
		if opened && documents.folders.len == 0 { return false }
		previous := graph.files[uri] or {
			if opened && graph.admits(uri) { return false }
			continue
		}
		view := store.view(id) or {
			if opened { return false }
			continue
		}
		imports := documents.files.imports(view)!
		if imports.paths != previous.imports.paths { return false }
	}
	graph.version = current
	return true
}

const empty_workspace = WorkspaceCache{}
const no_sources = CapturedSources{}

struct WorkspaceRead {
	documents &Documents @[required]
	graph     &WorkspaceCache = &empty_workspace
	files     CapturedSources = no_sources
}

fn (d &Documents) workspace_inputs(files []string) WorkspaceInputs {
	dirs := d.folders.map(string(it.path))
	return WorkspaceInputs{dirs, files, d.files.inputs()}
}

fn (mut d Documents) workspace() !WorkspaceRead {
	if mut cached := d.graph {
		read := WorkspaceRead{d, cached, no_sources}
		if cached.validate(mut d)! { return read }
	}
	mut files := []string{}
	if d.folders.len == 0 { files = d.store.open_uris() }
	input := d.workspace_source.discover(d.workspace_inputs(files))!
	graph := input.graph()!
	d.files.poll(0)!
	d.projects.structure++
	cache := &WorkspaceCache{
		WorkspaceGraph: graph
		version:        d.workspace_version()
	}
	d.symbols.retain(graph.local)
	d.graph = cache
	return WorkspaceRead{d, cache, input.files}
}

fn (mut d Documents) local_workspace() WorkspaceRead {
	local := WorkspaceRead{ documents: d }
	if d.folders.len == 0 && d.graph == none { return local }
	return d.workspace() or { local }
}

fn (mut d Documents) project(view View) !&Project {
	return d.local_workspace().focus(view)
}

fn (read &WorkspaceRead) focus(initial View) !&Project {
	mut d := read.documents
	read.load_dependencies(initial) or {
		return Fault{.content_modified, err.msg()}
	}
	view := d.project_view(initial.id)!
	for id, _ in d.lost {
		if id in d.projects.modules().owners { return lost_document }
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

fn (read &WorkspaceRead) load_dependencies(view View) ! {
	mut d := read.documents
	if !d.projects.needs_discovery(view)! { return }
	membership := read.membership(view.uri)!
	if d.projects.install(membership) {
		d.tokens = TokenCache{ budget: d.tokens.budget, clock: d.tokens.clock }
	}
	d.projects.discovered(d.store.view(view.id)!)
}

fn (read &WorkspaceRead) membership(uri string) !Membership {
	mut d := read.documents
	if modules := read.graph.dependencies(uri) {
		read.load([modules])!
		inputs := modules.inputs(d.store)!
		return Membership.from([inputs], read.graph.SourceSelection)
	}
	loaded := d.discover_file(uri)!
	membership := Membership.load(mut d.store, loaded)!
	d.files.seed(loaded.files)
	return membership
}

fn (d &Documents) discover_file(uri string) !Workspace {
	input := WorkspaceInputs{ files: [uri], sources: d.files.inputs() }
	return d.workspace_source.discover(input)
}

fn (mut d Documents) module_context(uri string) !ModuleGraph {
	read := d.local_workspace()
	if context := read.graph.context(uri) { return context }
	input := d.discover_file(uri)!
	graph := input.graph()!
	return graph.context(uri) or {
		return Fault{.request_failed, 'unknown module build context'}
	}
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
	if anchor !in read.graph.files { return base }
	context := read.graph.context(anchor) or {
		return Fault{.request_failed, 'ambiguous module build context'}
	}
	modules := if focus := reach {
		context.reachable(focus.uri, focus.direction) or { return base }
	} else {
		context.modules
	}
	read.load([modules])!
	return d.build(modules, base)
}

fn (mut d Documents) build(modules ModuleSet, base ?&Project) !&Project {
	inputs := modules.inputs(d.store)!
	return d.projects.workspace(inputs, base)
}

fn (read &WorkspaceRead) load(sets []ModuleSet) ! {
	mut d := read.documents
	mut disk := DiskChanges{}
	for modules in sets {
		for group in modules {
			read.stage(group.files, mut disk)!
		}
	}
	d.files.poll(0)!
	d.store.update_disk(disk)!
	d.files.seed(read.files)
}

fn (read &WorkspaceRead) stage(uris []string, mut disk DiskChanges) ! {
	mut d := read.documents
	for uri in uris {
		d.files.poll(0)!
		if uri in disk { continue }
		id := d.store.id(uri) or { FileId(-1) }
		d.synchronized(id)!
		if d.store.disk(id) != none { continue }
		file := read.files[uri] or { project.CapturedFile{} }
		if file.disk == none && d.store.is_open(id) { continue }
		disk[uri] = file.disk or { d.workspace_source.read(uri)! }
	}
}

fn (mut d Documents) change_folders(payload Payload) ! {
	params := payload.decode[lsp.DidChangeWorkspaceFoldersParams]()!
	added := params.event.added.map(it.uri)
	removed := params.event.removed.map(it.uri)
	change := d.folders.update(added, removed)!
	if change.after == d.folders { return }
	d.folders = change.after
	d.invalidate_paths(ChangedUris{ directories: change })
}

fn (mut d Documents) invalidate_paths(scope ChangedUris) {
	d.store.retain_disk(scope)
	d.symbols.retain(scope)
	d.projects.retain_open()
	d.imports.exports.retain(scope)
	d.graph = none
	d.invalidate_structure()
}

fn (mut d Documents) invalidate_structure() {
	d.imports.scopes.clear()
	d.projects.structure++
}

fn (mut d Documents) watched_files(payload Payload) ! {
	params := payload.decode[lsp.DidChangeWatchedFilesParams]()!
	d.refresh_workspace(params.changes)!
}

fn (mut d Documents) refresh_workspace(events []FileEvent) ! {
	mut changes := DiskChanges{}
	mut topology := false
	for i := events.len - 1; i >= 0; i-- {
		event := events[i]
		path := LocalPath.from_uri(event.uri)!
		discover := path.affects_discovery(event.kind != .changed)
		if !discover && !path.ends_with('.v') { continue }
		resolved := d.workspace_source.resolve_path(path)!
		uri := LocalPath.uri(resolved)!
		topology = topology || discover
		if uri in changes { continue }
		changes[uri] = none
		if event.kind == .deleted { continue }
		if d.store.loaded(uri) != none {
			changes[uri] = d.workspace_source.read(uri)!
		} else if graph := d.graph {
			topology = topology || uri in graph.files
		}
	}
	d.store.update_disk(changes)!
	if topology { d.invalidate_structure() }
	for uri, _ in changes {
		d.symbols.remove(uri)
		if d.imports.revision > 0 && uri.ends_with('.v') {
			d.imports.dirty[uri] = true
		}
		if topology { continue }
		mut graph := d.graph or { continue }
		id := d.store.id(uri) or { FileId(-1) }
		if d.store.is_open(id) { continue }
		slot := lower_bound(graph.local[..graph.warmed], uri)
		if slot >= graph.warmed { continue }
		if graph.local[slot] == uri { graph.warmed = slot }
	}
}
