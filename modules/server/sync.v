module server

import modules.formatting { IndentCursor }
import modules.lsp { DocumentVersion, FileAnchor, FileEvent }
import modules.project {
	LocalPath,
	WorkspaceRoots,
	EntryPaths,
	WorkspaceInputs,
}
import modules.analysis { Files, Projects, Project }
import modules.rpc { Fault, Payload }
import modules.text { Encoding }
import modules.vfs {
	FileId,
	UriAlias,
	View,
	ChangedUris,
	DiskChanges,
	UriFilter,
}

type SyncHandler = fn (mut Documents, Payload) !

const entries_changed = Documents.paths[lsp.EntryFilesParams]
const files_renamed = Documents.paths[lsp.RenameFilesParams]
const sync_handlers = map[string]SyncHandler{
	'workspace/didCreateFiles':            entries_changed
	'workspace/didDeleteFiles':            entries_changed
	'workspace/didRenameFiles':            files_renamed
	'workspace/didChangeWatchedFiles':     Documents.watched_files
	'workspace/didChangeWorkspaceFolders': Documents.change_folders
	'textDocument/didOpen':                Documents.open
	'textDocument/didChange':              Documents.change
	'textDocument/didSave':                Documents.save
	'textDocument/didClose':               Documents.close
}

enum DocumentTarget {
	editor
	disk
}

const stale_target = Fault{.content_modified, 'document target has changed'}
const lost_document = Fault{
	kind:    .content_modified
	message: 'document needs full synchronization'
}

struct Documents {
	workspace_source WorkspaceSource
mut:
	store     &vfs.Store
	encoding  Encoding = .utf16
	lost      map[FileId]i32
	files     &Files
	projects  &Projects
	tokens    TokenCache
	structure StructureReports
	indent    IndentCursor
	symbols   SymbolCatalog
	imports   ImportCatalog
	tests     TestMatches
	folders   WorkspaceRoots
	publisher ?&DiagnosticPublisher
	graph     ?&WorkspaceCache
	consumers ?&WorkspaceCache
}

fn Documents.new(store &vfs.Store, source WorkspaceSource) Documents {
	files := Files.new(store)
	return Documents{
		store:            store
		files:            files
		projects:         Projects.new(files)
		workspace_source: source
	}
}

fn (d &Documents) uri(requested string) !string {
	if id := d.store.id(requested) { return d.store.uri(id) }
	return d.canonical(requested)
}

fn (d &Documents) canonical(requested string) !string {
	return LocalPath.canonical(requested, d.workspace_source) or {
		return Fault{.invalid_params, err.msg()}
	}
}

fn (mut d Documents) file(requested string) !FileId {
	if id := d.store.find(requested, .loaded) { return id }
	uri := d.uri(requested)!
	if id := d.store.find(uri, .loaded) { return id }
	return d.load_disk(uri) or { return Fault{.invalid_params, err.msg()} }
}

fn (mut d Documents) view(requested string) !View {
	return d.project_view(d.file(requested)!)
}

fn (d &Documents) project_view(id FileId) !View {
	d.synchronized(id)!
	return d.store.view(id) or {
		return Fault{.content_modified, err.msg()}
	}
}

fn (mut d Documents) project(view View) !&Project {
	return WorkspaceRead.local(mut d).focus(view)
}

fn (mut d Documents) load_disk(uri string) !FileId {
	d.symbols.remove(uri)
	content := d.workspace_source.read(uri)!
	return d.store.set_disk(uri, content)
}

fn (d &Documents) validate(anchor FileAnchor) ! {
	if !d.store.current_at(anchor.file, anchor.revision) {
		return Fault{.content_modified, 'document has changed'}
	}
	d.synchronized(anchor.file)!
}

fn (d &Documents) snapshot(anchor FileAnchor) !View {
	d.validate(anchor)!
	return d.store.view(anchor.file) or {
		return Fault{.content_modified, err.msg()}
	}
}

fn (mut d Documents) target(view View, backing DocumentTarget) !DocumentVersion {
	uri := d.store.document_uri(view.id)!
	source := d.workspace_source
	canonical := LocalPath.canonical(uri, source) or { return stale_target }
	if canonical != view.uri { return stale_target }
	document := DocumentVersion{uri, view.version}
	if backing == .editor && view.version != none { return document }
	content := source.read(canonical) or { return stale_target }
	if content == view.text.content { return document }
	if view.version == none {
		d.symbols.remove(canonical)
		d.store.set_disk(canonical, content)!
	}
	return Fault{.content_modified, 'document differs from the saved file'}
}

fn (d &Documents) synchronized(id FileId) ! {
	if id in d.lost { return lost_document }
}

fn (mut d Documents) synchronize(note rpc.Notification) ! {
	handler := sync_handlers[note.method] or { return }
	payload := note.params or { return error('missing synchronization data') }
	return handler(mut d, payload)
}

fn (mut d Documents) open(payload Payload) ! {
	params := payload.decode[lsp.DidOpenParams]()!
	document := params.text_document
	version := document.version()!
	uri := d.uri(document.uri)!
	origin := UriAlias{uri, document.uri}
	id := d.store.open(origin, version, document.text)!
	d.tokens.remove(id)
	d.lost.delete(id)
}

fn (d &Documents) open_target(requested string, resolved ?string) !FileId {
	uri := resolved or { d.canonical(requested)! }
	mut target := d.store.find(requested, .open)
	if target == none && requested != uri {
		target = d.store.find(uri, .open)
	}
	id := target or {
		return Fault{.invalid_params, 'document is not open'}
	}
	if d.store.uri(id)! != uri { return stale_target }
	return id
}

fn (mut d Documents) save(payload Payload) ! {
	params := payload.decode[lsp.DidSaveParams]()!
	requested := params.text_document.uri
	if !LocalPath.has_scheme(requested) { return }
	path := LocalPath.from_uri(requested)!
	target := LocalPath(d.workspace_source.resolve_path(path)!)
	uri := LocalPath.uri(target)!
	id := d.open_target(requested, uri)!
	content := if text := params.text {
		text.decode_string()!
	} else {
		d.workspace_source.read(uri)!
	}
	first := d.store.disk(id) == none
	before := d.store.changes(0).revision
	d.store.set_disk(uri, content)!
	if d.store.changes(0).revision == before { return }
	if path.affects_discovery(first) || target.affects_discovery(first) {
		d.invalidate_structure()
	}
}

fn (mut d Documents) suspend(id FileId) {
	d.indent = IndentCursor{}
	d.structure = StructureReports{}
	d.tests = TestMatches{}
	d.tokens.remove(id)
	if mut publisher := d.publisher { publisher.withdraw(id) }
}

fn (mut d Documents) close(payload Payload) ! {
	params := payload.decode[lsp.DocumentParams]()!
	uri := d.uri(params.text_document.uri)!
	d.close_file(uri)!
}

fn (mut d Documents) close_file(uri string) ! {
	id := d.store.close(uri)!
	d.lost.delete(id)
	d.suspend(id)
	if uri.starts_with('file:') {
		d.load_disk(uri) or { d.store.remove_disk(uri) }
	}
	if d.store.open_count() > 0 {
		d.projects.retain_open()
		return
	}
	if mut cached := d.graph {
		if !cached.validate(mut d) or { false } { d.graph = none }
	}
	if mut cached := d.consumers {
		if !cached.validate(mut d) or { false } { d.consumers = none }
	}
	d.projects.retain_open()
	d.imports = ImportCatalog{}
	d.store.reset()
	version := WorkspaceVersion.of(d)
	if mut cached := d.graph { cached.version = version }
	if mut cached := d.consumers { cached.version = version }
}

fn (mut d Documents) change(payload Payload) ! {
	d.apply_change(payload) or {
		failure := err
		header := payload.decode[lsp.VersionedParams]() or { return failure }
		d.reject_change(header.text_document)
		return failure
	}
}

fn (mut d Documents) apply_change(payload Payload) ! {
	params := payload.decode[lsp.DidChangeParams]()!
	document := params.text_document
	id := d.store.id(document.uri) or { return error('unknown document') }
	version := document.version()!
	observed := d.lost[id] or { d.store.version(id)! }
	if version <= observed { return error('document version must increase') }
	edits := params.edits()!
	full := edits.len > 0 && edits[0].range == none
	if !full { d.synchronized(id)! }
	d.store.change(document.uri, version, edits, d.encoding)!
	d.lost.delete(id)
}

fn (mut d Documents) reject_change(document lsp.VersionedDocument) {
	id := d.store.id(document.uri) or { return }
	committed := d.store.version(id) or { return }
	observed := d.lost[id] or { committed }
	mut last := observed
	if version := document.version() {
		if version <= observed { return }
		last = version
	}
	if id !in d.lost {
		d.files.release(id)
		d.suspend(id)
	}
	d.lost[id] = last
}

fn (d &Documents) publications(at WorkspaceVersion) ?&DiagnosticPublisher {
	p := d.publisher?
	if p.checked == ?WorkspaceVersion(at) { return none }
	if d.store.open_count() == 0 && p.withdrawn.len == 0 { return none }
	return p
}

fn (mut d Documents) trim() {
	for uri in d.projects.trim() { d.store.remove_disk(uri) }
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

fn (d &Documents) workspace_inputs(files []string) WorkspaceInputs {
	return WorkspaceInputs{
		directories: d.folders.map(string(it.path))
		files:       files
		sources:     d.files.inputs()
	}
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
	graph := d.graph or { &empty_workspace }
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
		loaded := d.store.find(uri, .loaded) != none
		if loaded { changes[uri] = d.workspace_source.read(uri)! }
		topology = topology || (!loaded && uri in graph.files)
	}
	d.store.update_disk(changes)!
	if changes.len > 0 { d.tests = TestMatches{} }
	if topology { d.invalidate_structure() }
	index := d.consumers or { &empty_workspace }
	indexed := d.imports.revision > 0
	for uri, content in changes {
		d.symbols.remove(uri)
		if indexed && uri.ends_with('.v') { d.imports.dirty[uri] = true }
		if topology { continue }
		if content == none && uri in index.files { d.consumers = none }
	}
}

fn Documents.paths[T](mut documents Documents, payload Payload) ! {
	params := payload.decode[T]()!
	mut entries := EntryPaths{ resolver: documents.workspace_source }
	uris := $if T is lsp.RenameFilesParams {
		moves := params.paths()!
		entries.renamed(moves)!
	} $else {
		params.files.map(entries.resolve_uri(it.uri)!)
	}
	if uris.len > 0 { documents.invalidate_paths(ChangedUris.from(uris)) }
}
