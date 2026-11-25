module server

import os
import modules.sequence { deduplicate }
import modules.lexer { Identifier, Lexed }
import modules.analysis { Project, References, Source }
import modules.vfs { FileId }
import modules.hir { Occurrence, SymbolId }
import modules.project {
	CapturedFile,
	Module,
	SourceInputs,
	LocalPath,
	Workspace,
}
import modules.text { Encoding }
import modules.lsp { DocumentHighlight, Location, PositionParams }
import modules.rpc { Payload, Request }

fn (mut s Session) references(request Request) !Payload {
	params := request.arguments[lsp.ReferenceParams]()!
	point := s.position(params)!
	include := params.context.include_declaration
	options := ReferenceOptions{include, s.documents.encoding}
	control := s.documents.files.Control
	if local := point.Source.local(point.offset, control) {
		found := local.site.occurrences(control)!
		mut locations := []Location{cap: found.items.len}
		options.append_file(point.Source, found.items, mut locations)!
		return Payload.from(locations)
	}
	query := point.resolve(mut s.documents)!
	report := options.execute(mut s.documents, query)!
	return Payload.from(report)
}

fn (mut s Session) document_highlights(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	control := s.documents.files.Control
	source := point.Source
	items := if local := source.local(point.offset, control) {
		local.site.occurrences(control)!.items
	} else {
		query := point.resolve(mut s.documents)!
		found := query.project.references(query.file, query.offset)
		found.in_file(query.file).items
	}
	mut highlights := []DocumentHighlight{cap: items.len}
	for item in items {
		range := source.range(item.range, s.documents.encoding)!
		highlights << DocumentHighlight.from(range, item.kind)
	}
	return Payload.from(highlights)
}

@[noinit]
struct ReferenceResult {
	search      ReferenceSearch
	verified_at u64
	epoch       u64
	catalog     u64
	locations   []Location
	coverage    ReferenceCoverage @[required]
}

struct ReferenceCoverage {
mut:
	entries   map[string]bool
	recursive []project.ModulePath
}

fn (mut c ReferenceCoverage) include(input Module[&CapturedFile]) {
	path := input.path
	if path is project.ResolvedModule && path.subdirs.len > 0 {
		c.recursive << path
	}
	c.entries[path.identity()] = true
	for file in input.files { c.entries[file.uri] = true }
}

fn (c ReferenceCoverage) affected(uri string) bool {
	if uri in c.entries { return true }
	if !uri.starts_with('file:') { return false }
	path := LocalPath.from_uri(uri) or { return true }
	dir := os.dir(path)
	return dir in c.entries || c.recursive.any(it.includes(dir))
}

struct ReferenceOptions {
	include  bool
	encoding Encoding
}

fn (r ReferenceOptions) append_file(source Source, references []Occurrence,
	mut output []Location) ! {
	for reference in references {
		if !r.include && reference.kind == .declaration { continue }
		range := source.range(reference.range, r.encoding)!
		output << Location{source.view.uri, range}
	}
}

fn (r ReferenceOptions) append_project(snapshot &Project, found References,
	mut output []Location) ! {
	mut start := 0
	for slot, ref in found.items {
		end := slot + 1
		same_file := end < found.items.len && found.items[end].file == ref.file
		if same_file { continue }
		group := found.items[start..end]
		start = end
		source := snapshot.source(ref.file) or { continue }
		r.append_file(source, group, mut output)!
	}
}

fn (r ReferenceOptions) execute(mut d Documents,
	query ProjectPosition) ![]Location {
	snapshot := query.project
	link := snapshot.definition(query.file, query.offset) or { return [] }
	if link.target.symbol.kind != .declaration {
		found := snapshot.references(query.file, query.offset)
		mut locations := []Location{cap: found.items.len}
		r.append_project(snapshot, found, mut locations)!
		return locations
	}
	target := link.target.symbol
	source := snapshot.source(target.owner.file) or { return [] }
	item := source.index().item(target.owner) or { return [] }
	if item.module_local() {
		found := snapshot.declaration_references(target)
		mut locations := []Location{cap: found.items.len}
		r.append_project(snapshot, found, mut locations)!
		locations.sort_with_compare(ReferenceSearch.compare)
		deduplicate(mut locations)
		return locations
	}
	spelling := item.names[target.slot] or { return [] }
	name := Identifier.unescape(spelling)
	method := item.kind == .function_declaration && item.modifiers.has(.method)
	search := ReferenceSearch{
		ReferenceOptions: r
		name:             name
		selector:         method && name.is_identifier()
		target:           target
	}
	cached := search.cached(mut d, query.file)
	d.files.check()!
	if locations := cached {
		return locations
	}
	d.references = none
	return search.collect(mut d, query)
}

@[noinit]
struct ReferenceSearch {
	ReferenceOptions
	name     string
	selector bool
	target   SymbolId
}

fn (r ReferenceSearch) locations(snapshots []&Project) ![]Location {
	mut locations := []Location{}
	for snapshot in snapshots {
		found := snapshot.declaration_references(r.target)
		r.append_project(snapshot, found, mut locations)!
	}

	locations.sort_with_compare(ReferenceSearch.compare)
	deduplicate(mut locations)
	return locations
}

fn (search ReferenceSearch) cached(mut d Documents,
	file FileId) ?[]Location {
	memo := d.references or { return none }
	if memo.epoch != d.projects.structure {
		return none
	}
	if !d.projects.workspace_contains(file) {
		return none
	}
	changes := d.store.changes(memo.verified_at)
	revision := changes.revision
	catalog := memo.catalog == d.symbols.revision
	for id, _ in d.lost {
		uri := d.store.uri(id) or { return none }
		if memo.coverage.affected(uri) { return none }
	}
	if catalog && revision == memo.verified_at && memo.search == search {
		return memo.locations
	}
	if !d.projects.workspace_contains(search.target.owner.file) {
		return none
	}
	if !changes.complete { return none }
	for id in changes {
		if d.projects.workspace_contains(id) { continue }
		uri := d.store.uri(id) or { continue }
		if memo.coverage.affected(uri) { return none }
		view := d.store.view(id) or { continue }
		content := view.text.content
		if Identifier.may_occur(content, search.name) { return none }
	}
	possible := if memo.search.target == search.target && catalog {
		[]string{}
	} else {
		d.reference_candidates(search.name) or { return none }
	}
	for uri in possible {
		id := d.store.id(uri) or { return none }
		if !d.projects.workspace_contains(id) { return none }
	}
	snapshots := d.projects.workspace_snapshots() or { return none }
	if snapshots.len == 0 {
		return none
	}
	for snapshot in snapshots {
		d.check_project(snapshot) or { return none }
	}
	verified := snapshots.all(it.revision <= memo.verified_at)
	unchanged := memo.search == search && verified
	locations := if unchanged {
		memo.locations
	} else {
		search.locations(snapshots) or { return none }
	}
	d.files.check() or { return none }
	d.references = ReferenceResult{
		...memo
		search:      search
		verified_at: revision
		catalog:     d.symbols.revision
		locations:   locations
	}
	return locations
}

fn (search ReferenceSearch) collect(mut d Documents,
	query ProjectPosition) ![]Location {
	possible := d.reference_candidates(search.name)!
	provider := d.workspace_source
	snapshot := query.project
	requested := snapshot.source(query.file) or {
		return error('missing requested source')
	}
	inputs := d.files.inputs()
	control := inputs.control
	mut uris := []string{cap: possible.len}
	mut captured := map[string]string{}
	for uri in possible {
		d.files.check()!
		cached := inputs.content(uri)
		content := cached or { provider.read(uri)! }
		if !Identifier.may_occur(content, search.name) {
			continue
		}
		if search.selector && !Lexed.selects(content, search.name, control)! {
			continue
		}
		if cached == none {
			captured[uri] = content
		}
		uris << uri
	}
	target := d.store.uri(search.target.owner.file)!
	if target !in uris {
		uris << target
	}
	if requested.view.uri !in uris {
		uris << requested.view.uri
	}
	sources := SourceInputs{ ...inputs, captured: captured }
	loaded := provider.resolve(uris, sources)!
	mut relevant := []Workspace{}
	mut coverage := ReferenceCoverage{}
	for workspace in loaded {
		for input in workspace.modules { coverage.include(input) }
		if workspace.modules.any(it.files.any(it.uri == target)) {
			relevant << workspace
		}
	}
	for id, _ in d.lost {
		uri := d.store.uri(id)!
		if coverage.affected(uri) { d.synchronized(id)! }
	}
	snapshots := d.projects.read(relevant, snapshot)!
	for loaded_snapshot in snapshots {
		d.check_project(loaded_snapshot)!
	}
	locations := search.locations(snapshots)!
	d.files.check()!
	d.references = ReferenceResult{
		search:      search
		verified_at: d.store.changes(0).revision
		epoch:       d.projects.structure
		catalog:     d.symbols.revision
		locations:   locations
		coverage:    coverage
	}
	return locations
}

fn ReferenceSearch.compare(left &Location, right &Location) int {
	order := left.uri.compare(right.uri)
	if order != 0 {
		return order
	}
	a, b := left.range, right.range
	start := a.start.compare(b.start)
	return if start != 0 { start } else { a.end.compare(b.end) }
}
