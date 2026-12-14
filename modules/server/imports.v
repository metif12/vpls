module server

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
import modules.lsp {
	CompletionFormat,
	CompletionItem,
	CompletionReport,
	ImportAnchor,
	TextEdit,
}
import modules.parser { ParseBuffer }
import modules.project { ImportModule, ImportLookup, ExportPaths }
import modules.rpc { Fault, Payload }
import modules.sequence { SortedStrings }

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

fn ImportRequest.open(mut documents Documents, uri string) !ImportRequest {
	mut d := &documents
	mut index := &d.imports
	dirty := index.revision != d.store.visible_revision()
	if dirty || index.dirty.len > 0 {
		mut scan := ExportScan{ documents: d }
		scan.refresh()!
	}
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

fn ImportRequest.paths(point DocumentPosition, query ImportSegment,
	options lsp.CompletionOptions) !CompletionReport {
	mut d := point.documents
	mut request := ImportRequest.open(mut d, point.view.uri) or {
		d.files.poll(0)!
		return CompletionReport{}
	}
	paths := request.scope.names.prefixed(query.prefix)
	kind := options.kind(.module_name)
	range := point.view.text.range(query.start, query.end, d.encoding)!
	limit := int_min(completion_limit, paths.len)
	mut result := CompletionReport{}
	result.items.reserve[CompletionItem](limit)
	mut count := 0
	for path in paths {
		d.files.poll(0)!
		name := query.insertion(path) or { continue }
		request.resolve(path) or { continue }
		if count == limit {
			result.incomplete = true
			break
		}
		edit := TextEdit{range, name}
		item := CompletionItem{ label: name, kind: kind, text_edit: edit }
		result.items.write(item)
		count++
	}
	d.files.poll(0)!
	return result
}

struct ExportScan {
	documents &Documents
mut:
	buffer ParseBuffer
}

fn (mut scan ExportScan) read(uri string) !ExportFile {
	mut d := scan.documents
	if id := d.store.find(uri, .loaded) {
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
		header := scan.buffer.imports(content, control)!
		imports := ImportSummary.read(header.tree.root())
		return ExportFile{ uri: uri, imports: imports }
	}
	file := scan.buffer.source(content, .declarations, control)!
	return ExportFile.read(uri, file.tree.root())
}

fn (mut scan ExportScan) update(uri string) ! {
	mut d := scan.documents
	d.files.poll(0)!
	mut index := &d.imports
	file := scan.read(uri) or {
		d.files.poll(0)!
		index.exports.remove(uri)
		index.invalidate(uri)
		return
	}
	previous := index.exports.header(uri)
	index.exports.include(file)
	header := previous or {
		index.invalidate(uri)
		return
	}
	if *header != *file.imports { index.invalidate(uri) }
}

fn (mut scan ExportScan) refresh() ! {
	mut d := scan.documents
	mut index := &d.imports
	since := index.revision
	changes := d.store.changes(since)
	if !changes.complete {
		d.imports = ImportCatalog{ revision: d.store.visible_revision() }
		return
	}
	for id in changes {
		opened := d.store.open_state_changed_since(id, since)
		if !opened && !d.store.is_open(id) { continue }
		if opened { index.scopes.clear() }
		index.dirty[d.store.uri(id)!] = true
	}
	index.revision = d.store.visible_revision()
	for uri in index.dirty.keys() {
		known := index.exports.header(uri) != none || index.includes(uri)
		if known { scan.update(uri)! } else { index.invalidate(uri) }
		index.dirty.delete(uri)
	}
}

struct ExportRequest {
	ImportRequest
	paths ExportPaths
}

fn ExportRequest.open(mut documents Documents, uri string) !ExportRequest {
	mut d := &documents
	mut request := ImportRequest.open(mut d, uri)!
	mut scope := request.scope
	if paths := scope.index { return ExportRequest{request, paths} }
	mut lookup := request.resolver()!
	paths := lookup.exports(scope.names)!
	exports := ExportRequest{request, paths}
	d.imports.exports.retain(exports)
	mut scan := ExportScan{ documents: d }
	for path, _ in paths.files {
		d.files.poll(0)!
		if d.imports.exports.header(path) != none { continue }
		scan.update(path)!
	}
	d.files.poll(0)!
	scope.index = paths
	return exports
}

fn (r &ExportRequest) includes(uri string) bool {
	return uri in r.paths.files || r.documents.imports.includes(uri)
}

fn (mut r ExportRequest) candidate(query ImportQuery,
	entry Export) ?ImportCandidate {
	offer := query.candidate(entry)?
	if offer.change == none { return offer }
	group := r.resolve(entry.path)?
	return if entry.uri in group.files { offer } else { none }
}

fn (mut r ExportRequest) candidates(query ImportQuery,
	limit int) ![]ImportCandidate {
	mut d := r.documents
	mut matches := d.imports.exports.search(query.pattern, r.paths)
	mut items := []ImportCandidate{}
	for items.len < limit {
		d.files.poll(0)!
		entry := matches.next(d.files.Control) or { break }
		offer := r.candidate(query, entry) or { continue }
		items << offer
	}
	d.files.poll(0)!
	return items
}

fn (r &ExportRequest) declared(entry Export) !Declaration {
	mut d := r.documents
	if view := d.view(entry.uri) {
		source := d.files.source(view)!
		stamp := d.files.stamp(view)
		if decl := entry.resolve(source, stamp) { return decl }
	}
	d.imports.dirty[entry.uri] = true
	return stale_import
}

const stale_import = Fault{.content_modified, 'import changed'}

const completion_limit = 128

struct Suggestions {
	at        CompletionQuery
	documents &Documents
	options   lsp.CompletionOptions
}

fn Suggestions.list(mut session Session, request Call) !Payload {
	params := request.arguments[lsp.CompletionParams]()!
	point := session.position(params.PositionParams)!
	source := point.Source
	options := session.completion_options
	if path := source.module_path_at(point.offset) {
		mut paths := ImportRequest.paths(point, path, options)!
		return paths.finish()
	}
	control := request.Control
	query := source.completion(point.offset, control) or {
		control.poll(0)!
		mut empty := CompletionReport{}
		return empty.finish()
	}
	suggestions := Suggestions{query, point.documents, options}
	mut report := suggestions.complete()!
	return report.finish()
}

fn (s &Suggestions) complete() !CompletionReport {
	mut d := s.documents
	at := s.at
	format := s.format()!
	snapshot := d.project(at.view) or {
		d.files.poll(0)!
		local := at.complete(none, completion_limit)!
		if local.candidates.len == 0 { return err }
		return format.report(local)
	}
	found := at.complete(snapshot, completion_limit)!
	mut list := format.report(found)
	if !format.auto_import { return list }
	query := at.imports(snapshot, .suggest) or { return list }
	limit := completion_limit - found.candidates.len
	mut request := ExportRequest.open(mut d, at.view.uri) or {
		d.files.poll(0)!
		return list
	}
	offers := request.candidates(query, limit + 1)!
	list.incomplete = list.incomplete || offers.len > limit
	for offer in offers[..int_min(limit, offers.len)] {
		mut decl := ?Declaration(none)
		needed := format.needs_header(offer)
		if needed { decl = request.declared(offer.Export) or { continue } }
		list.items.write(format.imported(offer, decl))
	}
	return list
}

fn Suggestions.resolve(mut session Session, request Call) !Payload {
	invalid := Fault{.invalid_params, 'invalid completion item'}
	payload := request.params or { return invalid }
	mut item := payload.decode[lsp.CompletionItem]() or { return invalid }
	anchor := item.data or { return payload }
	mut d := &session.documents
	view := d.snapshot(anchor.source)!
	source := d.files.source(view)!
	stale := Fault{.content_modified, 'completion declaration has changed'}
	offset, control := anchor.offset, d.files.Control
	decl := if origin := anchor.import_from {
		at := source.completion(offset, control) or { return stale_import }
		suggestions := Suggestions{at, d, session.completion_options}
		suggestions.resolve_import(origin, mut item)!
	} else {
		source.declaration_at(offset) or { return stale }
	}
	item.describe(decl, session.completion_options, .resolve)
	return Payload.from(item)
}

fn (s &Suggestions) resolve_import(origin ImportAnchor,
	mut item CompletionItem) !Declaration {
	mut d := s.documents
	at := s.at
	snapshot := d.project(at.view)!
	query := at.imports(snapshot, .suggest) or { return stale_import }
	mut request := ExportRequest.open(mut d, at.view.uri)!
	paths := request.paths
	matches := d.imports.exports.search(query.pattern, paths)
	name := Identifier.unescape(item.filter_text)
	target := origin.ImportTarget
	entry := matches.find(name, target) or { return stale_import }
	if entry.stamp != origin.stamp { return stale_import }
	offer := request.candidate(query, entry) or { return stale_import }
	decl := request.declared(entry)!
	format := s.format()!
	expected := format.edit(offer.spelling, decl).TextEdit
	if item.text_edit != expected { return stale_import }
	edit := query.edit(offer) or { return decl }
	extra := at.view.text.range(edit.start, edit.end, d.encoding)!
	item.extra_edits = [TextEdit{extra, edit.text}]
	return decl
}

fn (s &Suggestions) format() !CompletionFormat {
	span := s.at.range
	text := s.at.view.text
	range := text.range(span.start, span.end, s.documents.encoding)!
	return CompletionFormat{s.options, s.at.CompletionSite, range}
}
