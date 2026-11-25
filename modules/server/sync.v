module server

import modules.lsp
import modules.analysis { Files, Projects, Project }
import modules.rpc {
	Fault,
	Notification,
	Payload,
	RemoteError,
	Request,
	Response,
}
import modules.text { Encoding }
import modules.vfs { FileId, View }
import modules.project { Membership }
import modules.task { Control }
import modules.lexer { NameMatch }

type SyncHandler = fn (mut Documents, Payload) !

struct Documents {
	workspace_source WorkspaceSource
mut:
	store      &vfs.Store
	encoding   Encoding = .utf16
	lost       map[FileId]i32
	files      &Files
	projects   &Projects
	tokens     TokenCache
	symbols    SymbolCatalog
	references ?ReferenceResult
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
	if id := d.store.id(requested) {
		return d.store.uri(id)
	}
	return d.workspace_source.canonical(requested) or {
		return Fault{.invalid_params, err.msg()}
	}
}

fn (mut d Documents) view(requested string) !View {
	uri := d.uri(requested)!
	if id := d.store.id(uri) {
		d.synchronized(id)!
		if view := d.store.view(id) {
			return view
		}
	}
	content := d.workspace_source.read(uri) or {
		return Fault{.invalid_params, err.msg()}
	}
	id := d.store.set_disk(uri, content)!
	return d.store.view(id)
}

fn (d &Documents) synchronized(id FileId) ! {
	if id !in d.lost {
		return
	}
	return Fault{.content_modified, 'document needs full synchronization'}
}

fn (mut d Documents) synchronize(note Notification) ! {
	handler := match note.method {
		'textDocument/didOpen' { SyncHandler(Documents.open) }
		'textDocument/didChange' { SyncHandler(Documents.change) }
		'textDocument/didClose' { SyncHandler(Documents.close) }
		else { return }
	}
	payload := note.params or { return error('missing synchronization data') }
	return handler(mut d, payload)
}

fn (mut d Documents) open(payload Payload) ! {
	params := payload.decode[lsp.DidOpenParams]()!
	document := params.text_document
	version := document.version()!
	uri := d.uri(document.uri)!
	id := d.store.open(uri, version, document.text)!
	d.store.alias(document.uri, id)!
	d.tokens.remove(id)
	d.lost.delete(id)
}

fn (mut d Documents) close(payload Payload) ! {
	params := payload.decode[lsp.DocumentParams]()!
	uri := d.uri(params.text_document.uri)!
	id := d.store.id(uri) or { return error('unknown document') }
	d.store.close(uri)!
	d.lost.delete(id)
	d.tokens.remove(id)
	d.close_analysis()
}

fn (mut d Documents) change(payload Payload) ! {
	params := payload.decode[lsp.DidChangeParams]() or {
		return d.reject_change(payload, err)
	}
	id := d.store.id(params.text_document.uri) or {
		return error('unknown document')
	}
	committed := d.store.version(id)!
	observed := d.lost[id] or { committed }
	version := params.text_document.version() or {
		d.lost[id] = observed
		d.files.release(id)
		return err
	}
	if version <= observed { return error('document version must increase') }
	d.apply_change(id, version, params) or {
		d.lost[id] = version
		d.files.release(id)
		return err
	}
	d.lost.delete(id)
}

fn (mut d Documents) apply_change(id FileId, version i32,
	params lsp.DidChangeParams) ! {
	edits := params.edits()!
	full := edits.len > 0 && edits[0].range == none
	if id in d.lost && !full {
		return error('document needs full synchronization')
	}
	d.store.change(params.text_document.uri, version, edits, d.encoding)!
}

fn (mut d Documents) reject_change(payload Payload, failure IError) ! {
	params := payload.decode[lsp.VersionedParams]() or { return failure }
	document := params.text_document
	uri := d.uri(document.uri) or { return failure }
	id := d.store.id(uri) or { return failure }
	committed := d.store.version(id) or { return failure }
	observed := d.lost[id] or { committed }
	version := document.version() or { observed }
	if version < observed {
		return failure
	}
	d.lost[id] = version
	d.files.release(id)
	return failure
}

fn (mut d Documents) project(initial View) !&Project {
	d.load_dependencies(initial) or {
		return Fault{.content_modified, err.msg()}
	}
	view := d.project_view(initial.id)!
	for id, _ in d.lost {
		if id in d.projects.modules().owners {
			d.synchronized(id)!
		}
	}
	return d.projects.project(view) or {
		return Fault{.content_modified, err.msg()}
	}
}

fn (mut d Documents) workspace_project(view View, base &Project) !&Project {
	if d.symbols.roots.len == 0 { return base }
	inventory := d.symbols.revision
	if known := d.projects.workspace(view.id, inventory) {
		d.check_project(known)!
		return known
	}
	inputs := d.files.inputs()
	uris := d.symbols.project_roots(view.uri, inputs)!
	groups := d.workspace_source.resolve(uris, inputs)!
	snapshot := d.projects.catalog_project(groups, base, inventory)!
	d.references = none
	d.check_project(snapshot)!
	return snapshot
}

fn (d &Documents) check_project(snapshot &Project) ! {
	for id, _ in d.lost {
		if snapshot.source(id) == none {
			continue
		}
		return d.synchronized(id)
	}
}

fn (d &Documents) project_view(id FileId) !View {
	d.synchronized(id)!
	return d.store.view(id) or {
		return Fault{.content_modified, err.msg()}
	}
}

fn (mut d Documents) close_analysis() {
	d.references = none
	if d.store.open_count() > 0 {
		d.projects.close()
		return
	}
	d.projects = Projects.new(d.files)
	d.files.clear()
	d.store.reset()
}

fn (mut d Documents) load_dependencies(view View) ! {
	provider := d.workspace_source
	if !d.projects.needs_discovery(view)! {
		return
	}
	loaded := provider.resolve([view.uri], d.files.inputs())!
	next := Membership.load(mut d.store, ...loaded)!
	for workspace in loaded {
		d.files.seed(workspace)!
	}
	if d.projects.install(next) {
		d.tokens = TokenCache{ budget: d.tokens.budget, clock: d.tokens.clock }
	}
	d.projects.discovered(d.store.view(view.id)!)
}

fn (mut d Documents) trim() {
	for uri in d.projects.trim() { d.store.remove_disk(uri) }
}

fn (d &Documents) reference_candidates(name string) ![]string {
	store := d.store
	mut candidates := []string{}
	query := NameMatch.identifier.fragments(name)
	mut opened := map[string]bool{}
	for id in store.open_files() {
		view := store.view(id) or { continue }
		opened[view.uri] = true
		if !view.text.content.contains(name) {
			continue
		}
		candidates << view.uri
	}
	for uri in d.symbols.matching(query, d.files.Control)! {
		if uri !in opened { candidates << uri }
	}
	candidates.sort()
	return candidates
}

fn (d &Documents) symbol_input(uri string) !text.Source {
	if id := d.store.id(uri) {
		if snapshot := d.store.disk(id) { return snapshot.Source }
	}
	provider := d.workspace_source
	return text.Source.new(provider.read(uri)!)!
}

fn (mut s Session) synchronize(note Notification) ! {
	if note.method == 'workspace/didChangeWatchedFiles' {
		payload := note.params or { return error('missing file changes') }
		params := payload.decode[lsp.DidChangeWatchedFilesParams]()!
		return s.refresh_workspace(params.events()!)
	}
	return s.documents.synchronize(note)
}

fn (s &Session) watch_workspace() Action {
	if !s.watch_files {
		return Silent{}
	}
	watcher := lsp.FileSystemWatcher{'**/{*.v,v.mod,.v.mod.stop}'}
	options := lsp.FileWatchOptions{[watcher]}
	registration := lsp.Registration{
		id:               'workspace-files'
		method:           'workspace/didChangeWatchedFiles'
		register_options: options
	}
	params := lsp.RegistrationParams{[registration]}
	return Request{
		id:     'workspace-files'
		method: 'client/registerCapability'
		params: Payload.from(params)
	}
}

fn (mut s Session) acknowledged(response Response) Action {
	id := response.id or { return Silent{} }
	if id !is string { return Silent{} }
	if id != 'workspace-files' {
		return s.refresh.acknowledge(id, response)
	}
	if response.outcome !is RemoteError {
		return Silent{}
	}
	detail := response.outcome.message
	message := lsp.LogMessage{
		message: 'file watching registration failed: ${detail}'
	}
	return Notification{'window/logMessage', Payload.from(message)}
}
