module server

import modules.lexer { SourceFilter }
import modules.vfs { DiskChanges }
import modules.sequence { deduplicate }
import modules.lsp { FileEvent }
import modules.project { LocalPath, SourceRoot }

fn (mut s Session) index_workspace(roots []string) ! {
	source := s.documents.workspace_source
	scopes := roots.map(SourceRoot.new(it)!)
	mut uris := source.files(roots)!
	uris.sort()
	deduplicate(mut uris)
	mut catalog := SymbolCatalog{
		sources:  SourceCatalog{ cap: uris.len }
		roots:    scopes
		revision: s.documents.symbols.revision + 1
		budget:   s.documents.symbols.budget
	}
	mut scratch := []u8{}
	control := s.documents.files.Control
	for uri in uris {
		control.check()!
		catalog.sources.index_file(source, uri, control, mut scratch)!
	}
	control.check()!
	s.documents.symbols = catalog
}

enum SourceUpdate {
	reload
	index
	remove
}

struct WorkspaceChanges {
mut:
	files       map[string]SourceUpdate
	directories map[string]bool
	rediscover  bool
}

fn (mut w WorkspaceChanges) observe(event FileEvent, catalog &SymbolCatalog) ! {
	path := LocalPath.from_uri(event.uri)!
	uri := path.canonical_uri()!
	indexed := catalog.contains(uri)
	w.files[uri] = match true {
		event.kind == .deleted { SourceUpdate.remove }
		indexed { .index }
		else { .reload }
	}
	if event.kind == .changed && path.is_manifest() {
		w.rediscover = true
		return
	}
	if event.kind == .changed && indexed { return }
	if catalog.roots.any(it.contains(uri)) {
		w.directories[uri.all_before_last('/')] = true
	} else if event.kind == .changed {
		return
	}
	w.rediscover = true
}

fn (mut w WorkspaceChanges) reconcile(d &Documents) ! {
	if w.directories.len == 0 { return }
	directories := w.directories.keys()
	mut selected := map[string]bool{}
	for uri in d.workspace_source.select(directories)! { selected[uri] = true }
	for directory in directories {
		d.symbols.sources.removed(directory, selected, mut w.files)
	}
	for uri, _ in selected {
		if uri in w.files || !d.symbols.contains(uri) { w.files[uri] = .index }
	}
}

fn (mut w WorkspaceChanges) apply(mut d Documents) ! {
	w.reconcile(d)!
	mut disk := DiskChanges{}
	mut filters := map[string]SourceFilter{}
	for uri, update in w.files {
		if update == .remove { disk[uri] = none }
		loaded := d.store.id(uri) != none
		needs_content := update == .index || (update == .reload && loaded)
		if !needs_content { continue }
		content := d.workspace_source.read(uri)!
		if loaded { disk[uri] = content }
		if update == .reload { continue }
		filters[uri] = SourceFilter.new(content, d.files.Control)!
	}
	d.store.update_disk(disk)!
	d.symbols.revision++
	for uri, update in w.files {
		if update == .reload { continue }
		d.symbols.remove(uri)
		d.symbols.sources.update(uri, filters[uri] or { none })
	}
	if w.rediscover { d.projects.structure++ }
}

fn (mut s Session) refresh_workspace(events []FileEvent) ! {
	if events.len == 0 { return }
	mut changes := WorkspaceChanges{}
	for event in events { changes.observe(event, s.documents.symbols)! }
	changes.apply(mut s.documents)!
}
