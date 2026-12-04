module server

import os
import modules.lexer { Identifier }
import modules.analysis {
	CompletionQuery,
	Declaration,
	Export,
	ExportFile,
	Exports,
	ImportCandidate,
	ImportQuery,
	SourceEdit,
}
import modules.hir { Span }
import modules.lsp {
	CodeAction,
	CompletionItem,
	CompletionList,
	ImportAnchor,
	TextEdit,
}
import modules.parser { ParseBuffer }
import modules.project { ImportLookup, ImportPaths }
import modules.rpc { Fault }
import modules.vfs { View }

struct ImportScope {
mut:
	paths ImportPaths
	valid map[string]bool
}

struct ImportCatalog {
mut:
	exports  Exports
	scopes   map[string]&ImportScope
	dirty    map[string]bool
	revision u64
}

fn (mut index ImportCatalog) invalidate_paths() {
	for _, mut scope in index.scopes { scope.valid.clear() }
}

struct ImportRequest {
	uri       string
	documents &Documents
	scope     &ImportScope
mut:
	lookup ?ImportLookup
}

fn (mut r ImportRequest) resolver() !ImportLookup {
	if lookup := r.lookup { return lookup }
	d := r.documents
	inputs := project.ImportInputs{
		SourceInputs: d.files.inputs()
		headers:      &d.imports.exports
	}
	lookup := d.workspace_source.imports(r.uri, inputs)!
	r.lookup = lookup
	return lookup
}

fn (mut d Documents) export_file(uri string,
	mut buffer ParseBuffer) !ExportFile {
	if id := d.store.loaded(uri) {
		view := d.project_view(id)!
		if !view.text.content.contains('pub') {
			header := d.files.imports(view)!
			return ExportFile{ imports: header }
		}
		file := d.files.parse(view, .declarations)!
		return ExportFile.read(file.syntax.tree.root())
	}
	content := d.workspace_source.read(uri)!
	control := d.files.Control
	if !content.contains('pub') {
		if !content.contains('import') { return ExportFile{} }
		header := buffer.imports(content, control)!
		return ExportFile.read(header.tree.root())
	}
	file := buffer.source(content, .declarations, control)!
	return ExportFile.read(file.tree.root())
}

fn (mut d Documents) update_exports(uri string, mut buffer ParseBuffer) ! {
	d.files.check()!
	mut index := &d.imports
	file := d.export_file(uri, mut buffer) or {
		d.files.check()!
		index.exports.remove(uri)
		index.invalidate_paths()
		return
	}
	if previous := index.exports.header(uri) {
		changed := previous.paths != file.imports.paths
		if changed { index.invalidate_paths() }
	}
	index.exports.include(uri, file)
}

fn (mut d Documents) sync_exports(mut buffer ParseBuffer) ! {
	since := d.imports.revision
	changes := d.store.changes(since)
	if !changes.complete { d.imports = ImportCatalog{} }
	mut index := &d.imports
	for id in changes {
		opened := d.store.open_state_changed_since(id, since)
		if !opened && !d.store.is_open(id) { continue }
		if opened { index.scopes.clear() }
		index.dirty[d.store.uri(id)!] = true
	}
	index.revision = d.store.visible_revision()
	for uri, _ in index.dirty {
		known := index.exports.header(uri) != none
		if !known { index.invalidate_paths() }
		if known || d.store.loaded(uri) != none {
			d.update_exports(uri, mut buffer)!
		}
		index.dirty.delete(uri)
	}
}

fn (mut d Documents) import_request(uri string) !ImportRequest {
	mut buffer := ParseBuffer{}
	d.sync_exports(mut buffer)!
	mut index := &d.imports
	dir := if uri.starts_with('file:') { os.dir(uri) } else { uri }
	if scope := index.scopes[dir] {
		return ImportRequest{uri, d, scope, none}
	}
	mut scope := &ImportScope{}
	mut request := ImportRequest{uri, d, scope, none}
	mut lookup := request.resolver()!
	scope.paths = lookup.paths()!
	for path, _ in scope.paths.files {
		d.files.check()!
		if index.exports.header(path) != none { continue }
		d.update_exports(path, mut buffer)!
	}
	d.files.check()!
	open := d.store.open_files().map(d.store.uri(it)!)
	mut visible := index.scopes.values().map(it.paths)
	visible << scope.paths
	index.exports.retain(visible, open)
	if uri in open { index.scopes[dir] = scope }
	return request
}

fn (mut r ImportRequest) candidate(query ImportQuery,
	entry Export) ?ImportCandidate {
	offer := query.candidate(entry)?
	if offer.change == none { return offer }
	mut scope := r.scope
	if entry.path !in scope.valid {
		mut lookup := r.resolver() or { return none }
		ok := lookup.allows(entry.ImportTarget) or { return none }
		scope.valid[entry.path] = ok
	}
	return if scope.valid[entry.path] { offer } else { none }
}

fn (mut d Documents) import_candidates(query ImportQuery,
	limit int) ![]ImportCandidate {
	mut request := d.import_request(query.view.uri) or {
		d.files.check()!
		return []
	}
	mut index := &d.imports.exports
	mut matches := index.search(query.pattern, request.scope.paths)
	mut items := []ImportCandidate{}
	for items.len < limit {
		d.files.check()!
		entry := matches.next(d.files.Control) or { break }
		offer := request.candidate(query, entry) or { continue }
		items << offer
	}
	d.files.check()!
	return items
}

fn (mut s Session) completions(at CompletionQuery) !CompletionList {
	mut d := &s.documents
	span := at.range
	range := at.view.text.range(span.start, span.end, d.encoding)!
	options := s.completion_options
	snapshot := d.project(at.view) or {
		d.files.check()!
		local := at.complete(none, completion_limit)!
		if local.candidates.len == 0 { return err }
		return options.report(local, range)
	}
	found := at.complete(snapshot, completion_limit)!
	mut list := options.report(found, range)
	if !options.auto_import { return list }
	query := at.imports(snapshot, .suggest) or { return list }
	limit := completion_limit - list.items.len
	offers := d.import_candidates(query, limit + 1)!
	list.is_incomplete = list.is_incomplete || offers.len > limit
	site := at.CompletionSite
	for offer in offers[..int_min(limit, offers.len)] {
		mut decl := ?Declaration(none)
		if options.needs_header(offer, site) {
			decl = d.exported(offer.Export) or { continue }
		}
		list.items << options.imported(site, range, offer, decl)
	}
	d.imports.revision = d.store.visible_revision()
	return list
}

const stale_import = Fault{.content_modified, 'import changed'}

fn (mut d Documents) exported(entry Export) !Declaration {
	if view := d.view(entry.uri) {
		source := d.files.source(view)!
		if decl := entry.declaration(source) { return decl }
	}
	d.imports.dirty[entry.uri] = true
	return stale_import
}

fn (mut s Session) resolve_import(at CompletionQuery, origin ImportAnchor,
	mut item CompletionItem) !Declaration {
	mut d := &s.documents
	snapshot := d.project(at.view)!
	query := at.imports(snapshot, .suggest) or { return stale_import }
	mut request := d.import_request(at.view.uri)!
	paths := request.scope.paths
	matches := d.imports.exports.search(query.pattern, paths)
	name := Identifier.unescape(item.filter_text)
	target := origin.ImportTarget
	entry := matches.find(name, target) or { return stale_import }
	if entry.stamp != origin.stamp { return stale_import }
	offer := request.candidate(query, entry) or { return stale_import }
	decl := d.exported(entry)!
	span := query.range
	text := query.view.text
	range := text.range(span.start, span.end, d.encoding)!
	options := s.completion_options
	site := at.CompletionSite
	insert := options.insertion(offer.spelling, site, decl)
	expected := TextEdit{range, insert.text}
	if item.text_edit != expected { return stale_import }
	edit := query.edit(offer) or { return decl }
	change := edit.range
	extra := text.range(change.start, change.end, d.encoding)!
	item.extra_edits = [TextEdit{extra, edit.text}]
	return decl
}

fn (mut s Session) import_fixes(view View, selection Span) ![]CodeAction {
	mut d := &s.documents
	source := d.files.source(view)!
	queries := source.import_targets(selection, d.files.Control)
	if queries.len == 0 { return [] }
	snapshot := d.project(view) or {
		d.files.check()!
		return []
	}
	mut actions := []CodeAction{}
	for at in queries {
		query := at.imports(snapshot, .exact) or { continue }
		offers := d.import_candidates(query, completion_limit)!
		for offer in offers {
			actions << s.import_action(query, offer)!
		}
	}
	return actions
}

fn (mut s Session) import_action(query ImportQuery,
	offer ImportCandidate) !CodeAction {
	mut edits := []SourceEdit{cap: 2}
	if edit := query.edit(offer) { edits << edit }
	name := query.range.text(query.view.text.content)
	if offer.spelling != name {
		edits << SourceEdit{query.range, offer.spelling}
	}
	workspace := s.action_edit(query.view, edits)!
	title := 'Import `${name}` from `${offer.path}`'
	return CodeAction{title, lsp.quickfix, workspace, none}
}

fn (s &Session) pending_imports() ?View {
	if !s.completion_options.auto_import { return none }
	d := &s.documents
	if d.folders.len == 0 { return none }
	if d.imports.scopes.len > 0 { return none }
	open := d.store.open_files()
	if open.len == 0 { return none }
	return d.project_view(open.last()) or { none }
}
