module server

import modules.text { Replacement }
import os
import modules.ast { ImportSegment, ImportSummary }
import modules.lexer { Identifier }
import modules.analysis {
	CompletionQuery,
	Declaration,
	Export,
	ExportFile,
	Exports,
	ImportCandidate,
	ImportQuery,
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
import modules.project {
	ImportModule,
	ImportLookup,
	ExportPaths,
}
import modules.rpc { Fault }
import modules.sequence { SortedStrings }
import modules.vfs { View }

struct ImportScope {
	exports &Exports
mut:
	names   SortedStrings
	index   ?ExportPaths
	modules map[string]ImportModule
	inputs  map[string]bool
}

fn (mut scope ImportScope) header(uri string) ?&ImportSummary {
	scope.inputs[uri] = true
	return scope.exports.header(uri)
}

struct ImportCatalog {
mut:
	exports  Exports
	scopes   map[string]&ImportScope
	dirty    map[string]bool
	revision u64
}

fn (mut index ImportCatalog) invalidate(uri string) {
	for _, mut scope in index.scopes {
		if uri !in scope.inputs { continue }
		scope.modules.clear()
		scope.inputs.clear()
	}
}

fn (index &ImportCatalog) includes(uri string) bool {
	for _, scope in index.scopes {
		paths := scope.index or { continue }
		if uri in paths.files { return true }
	}
	return false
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
		headers:      r.scope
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
			return ExportFile{ uri: uri, imports: header }
		}
		file := d.files.parse(view, .declarations)!
		return ExportFile.read(uri, file.syntax.tree.root())
	}
	content := d.workspace_source.read(uri)!
	control := d.files.Control
	if !content.contains('pub') {
		header := buffer.imports(content, control)!
		imports := ImportSummary.read(header.tree.root())
		return ExportFile{ uri: uri, imports: imports }
	}
	file := buffer.source(content, .declarations, control)!
	return ExportFile.read(uri, file.tree.root())
}

fn (mut d Documents) update_exports(uri string, mut buffer ParseBuffer) ! {
	d.files.poll(0)!
	mut index := &d.imports
	file := d.export_file(uri, mut buffer) or {
		d.files.poll(0)!
		index.exports.remove(uri)
		index.invalidate(uri)
		return
	}
	previous := index.exports.header(uri)
	index.exports.include(file)
	if header := previous {
		if *header == *file.imports { return }
	}
	index.invalidate(uri)
}

fn (mut d Documents) sync_exports() ! {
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
	mut buffer := ParseBuffer{}
	for uri in index.dirty.keys() {
		if index.exports.header(uri) != none || index.includes(uri) {
			d.update_exports(uri, mut buffer)!
		} else {
			index.invalidate(uri)
		}
		index.dirty.delete(uri)
	}
}

fn (mut d Documents) import_request(uri string) !ImportRequest {
	d.sync_exports()!
	mut index := &d.imports
	dir := if uri.starts_with('file:') { os.dir(uri) } else { uri }
	if scope := index.scopes[dir] {
		return ImportRequest{uri, d, scope, none}
	}
	mut scope := &ImportScope{ exports: &index.exports }
	mut request := ImportRequest{uri, d, scope, none}
	mut lookup := request.resolver()!
	scope.names = lookup.spellings()!
	d.files.poll(0)!
	id := d.store.id(uri) or { return request }
	if d.store.is_open(id) { index.scopes[dir] = scope }
	return request
}

struct ExportRequest {
	ImportRequest
	paths ExportPaths
}

fn (r &ExportRequest) includes(uri string) bool {
	return uri in r.paths.files || r.documents.imports.includes(uri)
}

fn (mut d Documents) export_request(uri string) !ExportRequest {
	mut request := d.import_request(uri)!
	mut scope := request.scope
	if paths := scope.index { return ExportRequest{request, paths} }
	mut lookup := request.resolver()!
	paths := lookup.exports(scope.names)!
	exports := ExportRequest{request, paths}
	d.imports.exports.retain(exports)
	mut buffer := ParseBuffer{}
	for path, _ in paths.files {
		d.files.poll(0)!
		if d.imports.exports.header(path) != none { continue }
		d.update_exports(path, mut buffer)!
	}
	d.files.poll(0)!
	scope.index = paths
	return exports
}

fn (mut r ImportRequest) resolve(path string) ?ImportModule {
	mut scope := r.scope
	group := scope.modules[path] or {
		mut lookup := r.resolver() or { return none }
		found := lookup.resolve(path) or { return none }
		scope.modules[path] = found
		found
	}
	return if group.allows(r.uri) { group } else { none }
}

fn (mut s Session) module_paths(point DocumentPosition,
	query ImportSegment) !CompletionList {
	mut d := &s.documents
	mut request := d.import_request(point.view.uri) or {
		d.files.poll(0)!
		return CompletionList{}
	}
	paths := request.scope.names.prefixed(query.prefix)
	kind := s.completion_options.kind(.module_name)
	range := point.view.text.range(query.start, query.end, d.encoding)!
	limit := int_min(completion_limit, paths.len)
	mut items := []CompletionItem{cap: limit}
	for path in paths {
		d.files.poll(0)!
		name := query.insertion(path) or { continue }
		request.resolve(path) or { continue }
		if items.len == limit { return CompletionList{true, items} }
		edit := TextEdit{range, name}
		items << CompletionItem{ label: name, kind: kind, text_edit: edit }
	}
	d.files.poll(0)!
	return CompletionList{false, items}
}

fn (mut r ExportRequest) candidate(query ImportQuery,
	entry Export) ?ImportCandidate {
	offer := query.candidate(entry)?
	if offer.change == none { return offer }
	group := r.resolve(entry.path)?
	return if entry.uri in group.files { offer } else { none }
}

fn (mut d Documents) import_candidates(query ImportQuery,
	limit int) ![]ImportCandidate {
	mut request := d.export_request(query.view.uri) or {
		d.files.poll(0)!
		return []
	}
	mut index := &d.imports.exports
	mut matches := index.search(query.pattern, request.paths)
	mut items := []ImportCandidate{}
	for items.len < limit {
		d.files.poll(0)!
		entry := matches.next(d.files.Control) or { break }
		offer := request.candidate(query, entry) or { continue }
		items << offer
	}
	d.files.poll(0)!
	return items
}

fn (mut s Session) completions(at CompletionQuery) !CompletionList {
	mut d := &s.documents
	span := at.range
	range := at.view.text.range(span.start, span.end, d.encoding)!
	options := s.completion_options
	snapshot := d.project(at.view) or {
		d.files.poll(0)!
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
	return list
}

const stale_import = Fault{.content_modified, 'import changed'}

fn (mut d Documents) exported(entry Export) !Declaration {
	if view := d.view(entry.uri) {
		source := d.files.source(view)!
		stamp := d.files.stamp(view)
		if decl := entry.resolve(source, stamp) { return decl }
	}
	d.imports.dirty[entry.uri] = true
	return stale_import
}

fn (mut s Session) resolve_import(at CompletionQuery, origin ImportAnchor,
	mut item CompletionItem) !Declaration {
	mut d := &s.documents
	snapshot := d.project(at.view)!
	query := at.imports(snapshot, .suggest) or { return stale_import }
	mut request := d.export_request(at.view.uri)!
	paths := request.paths
	matches := d.imports.exports.search(query.pattern, paths)
	name := Identifier.unescape(item.filter_text)
	target := origin.ImportTarget
	entry := matches.find(name, target) or { return stale_import }
	if entry.stamp != origin.stamp { return stale_import }
	offer := request.candidate(query, entry) or { return stale_import }
	decl := d.exported(entry)!
	span := query.range
	document := query.view.text
	range := document.range(span.start, span.end, d.encoding)!
	options := s.completion_options
	site := at.CompletionSite
	insert := options.insertion(offer.spelling, site, decl)
	expected := TextEdit{range, insert.text}
	if item.text_edit != expected { return stale_import }
	edit := query.edit(offer) or { return decl }
	extra := document.range(edit.start, edit.end, d.encoding)!
	item.extra_edits = [TextEdit{extra, edit.text}]
	return decl
}

fn (mut s Session) import_fixes(view View, selection Span) ![]CodeAction {
	mut d := &s.documents
	source := d.files.source(view)!
	queries := source.import_targets(selection, d.files.Control)
	if queries.len == 0 { return [] }
	snapshot := d.project(view) or {
		d.files.poll(0)!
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
	mut edits := []Replacement{cap: 2}
	if edit := query.edit(offer) { edits << edit }
	name := query.range.text(query.view.text.content)
	if offer.spelling != name {
		edits << Replacement{query.range.start, query.range.end, offer.spelling}
	}
	workspace := s.action_edit(query.view, edits)!
	title := 'Import `${name}` from `${offer.path}`'
	return CodeAction{title, lsp.quickfix, workspace, none}
}

fn (s &Session) pending_imports() ?View {
	if !s.completion_options.auto_import { return none }
	d := &s.documents
	if d.folders.len == 0 { return none }
	for _, scope in d.imports.scopes {
		if scope.index != none { return none }
	}
	open := d.store.open_files()
	if open.len == 0 { return none }
	return d.project_view(open.last()) or { none }
}
