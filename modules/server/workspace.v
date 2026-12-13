module server

import modules.analysis { Project, Projects }
import modules.lsp { FileAnchor, FileEvent }
import modules.rpc { Fault, Payload }
import modules.project {
	CapturedSources,
	ImportHeaders,
	WorkspaceInputs,
	WorkspaceScope,
	LocalPath,
	Membership,
	ModuleContext,
	ModuleSet,
	Workspace,
	WorkspaceGraph,
}
import modules.vfs { DiskChanges, FileId, UriFilter, View }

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

struct WorkspaceCache {
	WorkspaceGraph
	scope WorkspaceScope
mut:
	version WorkspaceVersion
	warmed  bool
}

fn (g &WorkspaceCache) changes_sources(uri string, opened bool) bool {
	if !g.admits(uri, g.scope) { return false }
	return g.scope == .dependencies || !opened || !g.local.includes(uri)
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
		new_file := opened && uri !in graph.files
		visible := store.is_open(id)
		if new_file && graph.changes_sources(uri, visible) { return false }
		previous := graph.files[uri] or { continue }
		if opened && store.find(uri, .loaded) == none { return false }
		view := store.view(id) or { continue }
		imports := documents.files.imports(view)!
		if *imports != *previous.imports { return false }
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
	return WorkspaceInputs{
		directories: d.folders.map(string(it.path))
		files:       files
		sources:     d.files.inputs()
	}
}

fn (mut d Documents) workspace(scope WorkspaceScope) !WorkspaceRead {
	global := scope == .consumers && d.folders.len > 0
	use_consumers := global || (scope == .symbols && d.consumers != none)
	previous := if use_consumers { d.consumers } else { d.graph }
	mut changed := false
	if mut cached := previous {
		valid := cached.validate(mut d)!
		ready := scope != .symbols || cached.scope != .dependencies
		if valid && ready { return WorkspaceRead{d, cached, no_sources} }
		if use_consumers { d.consumers = none }
		changed = !use_consumers && !valid
	}
	mut files := []string{}
	if d.folders.len == 0 { files = d.store.open_uris() }
	inputs := WorkspaceInputs{
		...d.workspace_inputs(files)
		scope:   scope
		headers: if global { ImportHeaders(&d.symbols) } else { none }
	}
	input := d.workspace_source.discover(inputs)!
	graph := input.graph()
	d.files.poll(0)!
	if changed { d.projects.structure++ }
	cache := &WorkspaceCache{
		WorkspaceGraph: graph
		scope:          scope
		version:        d.workspace_version()
	}
	if !global { d.graph = cache }
	if scope != .dependencies { d.symbols.retain(graph.local) }
	covered := scope == .symbols && graph.local.all(it in graph.files)
	if global || covered { d.consumers = cache }
	return WorkspaceRead{d, cache, input.files}
}

fn (mut s Session) prime_workspace() ! {
	mut d := &s.documents
	read := d.workspace(.consumers)!
	read.prepare_symbols()!
	if !s.completion_options.auto_import { return }
	open := d.store.open_files()
	if open.len == 0 { return }
	view := d.project_view(open.last())!
	d.export_request(view.uri)!
}

fn (mut d Documents) local_workspace() WorkspaceRead {
	local := WorkspaceRead{ documents: d }
	if d.folders.len == 0 && d.graph == none { return local }
	return d.workspace(.dependencies) or { local }
}

fn (mut d Documents) project(view View) !&Project {
	return d.local_workspace().focus(view)
}

fn (read &WorkspaceRead) focus(view View) !&Project {
	mut d := read.documents
	read.dependencies(view) or {
		return Fault{.content_modified, err.msg()}
	}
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

fn (read &WorkspaceRead) dependencies(view View) ! {
	mut d := read.documents
	d.validate(FileAnchor{view.id, view.revision})!
	if !d.projects.needs_discovery(view.id)! { return }
	membership := read.membership(view.uri)!
	if d.projects.install(membership, view.id) {
		d.tokens = TokenCache{ budget: d.tokens.budget, clock: d.tokens.clock }
	}
}

fn (read &WorkspaceRead) membership(uri string) !Membership {
	mut d := read.documents
	if modules := read.graph.dependencies(uri) {
		read.load([modules])!
		inputs := modules.inputs(d.store)!
		return read.graph.SourceSelection.membership([inputs])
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

fn (mut d Documents) module_context(uri string) !ModuleContext {
	read := d.local_workspace()
	if context := read.graph.context(uri) { return context }
	input := d.discover_file(uri)!
	graph := input.graph()
	return graph.context(uri) or {
		return Fault{.request_failed, 'unknown module build context'}
	}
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
		id := d.store.find(uri, .loaded)
		if id != none { d.synchronized(id)! }
		if d.store.disk(id) != none { continue }
		file := read.files[uri] or { project.CapturedFile{} }
		if file.disk == none && id != none { continue }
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
	d.invalidate_paths(change)
}

fn (mut d Documents) invalidate_paths(scope UriFilter) {
	d.store.retain_disk(scope)
	d.symbols.retain(scope)
	d.projects.retain_open()
	d.imports.exports.retain(scope)
	d.graph = none
	d.invalidate_structure()
}

fn (mut d Documents) invalidate_structure() {
	d.imports.scopes.clear()
	d.consumers = none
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
		if d.store.find(uri, .loaded) != none {
			changes[uri] = d.workspace_source.read(uri)!
		} else if graph := d.graph {
			topology = topology || uri in graph.files
		}
	}
	d.store.update_disk(changes)!
	if changes.len > 0 { d.tests = TestMatches{} }
	if topology { d.invalidate_structure() }
	index := d.consumers or { &empty_workspace }
	for uri, content in changes {
		d.symbols.remove(uri)
		if d.imports.revision > 0 && uri.ends_with('.v') {
			d.imports.dirty[uri] = true
		}
		if topology { continue }
		if content == none && uri in index.files { d.consumers = none }
	}
}
