module server

import modules.analysis {
	Declaration,
	DefinitionSite,
	Project,
}
import modules.hir { Occurrence, Occurrences, Span, DefinitionLink, SymbolId }
import modules.lexer { Identifier }
import modules.project {
	Builds,
	ModuleInputs,
	Reachability,
	WorkspaceScope,
}
import modules.resolve { MemberSite }
import modules.sequence { sort_unique }
import modules.vfs { FileId }
import modules.lsp { DocumentHighlight, Location, PositionParams }
import modules.rpc { Payload }

enum ReferenceSet {
	all
	uses
}

fn (mut s Session) references(request Call) !Payload {
	params := request.arguments[lsp.ReferenceParams]()!
	point := s.position(params.PositionParams)!
	found := point.occurrences(none)!
	include := params.context.include_declaration
	set := if include { ReferenceSet.all } else { .uses }
	return Payload.from(s.documents.locations(found, set)!)
}

fn (p DocumentPosition) occurrences(file ?FileId) !Occurrences {
	mut documents := p.documents
	if local := p.local_binding() {
		return local.site.occurrences(documents.files.Control)!.Occurrences
	}
	at := p.resolve()!
	if file != none && p.index().surface.templates.len == 0 {
		site := at.site(.symbol) or { return hir.no_occurrences }
		return at.project.usages(site, file)
	}
	return at.occurrences(file)
}

fn (q ProjectPosition) references(set ReferenceSet) ![]Location {
	found := q.occurrences(none)!
	return q.documents.locations(found, set)
}

fn (d &Documents) locations(all Occurrences, set ReferenceSet) ![]Location {
	mut locations := []Location{cap: all.items.len}
	for group in all.by_file() {
		view := d.project_view(group[0].file)!
		mut cursor := view.text.cursor(d.encoding)
		for use in group {
			if set == .uses && use.kind == .declaration { continue }
			range := cursor.range(use.range.start, use.range.end)!
			locations << Location{view.uri, range}
		}
	}
	sort_unique(mut locations)
	return locations
}

fn (q ProjectPosition) occurrences(file ?FileId) !Occurrences {
	mut documents := q.documents
	site := q.site(.symbol) or { return hir.no_occurrences }
	target := q.target(site) or { return q.project.usages(site, file) }
	mut items := []Occurrence{}
	builds := target.builds(SearchScope.uses)!
	for i in 0 .. builds.len() {
		snapshot := builds.project(i)!
		found := snapshot.usages(site, file)
		documents.files.poll(0)!
		if builds.len() == 1 { return found }
		items << found.items
	}
	return Occurrences.sorted(mut items)
}

fn (mut s Session) document_highlights(request Call) !Payload {
	point := s.position(request.arguments[PositionParams]()!)!
	found := point.occurrences(point.view.id)!
	items := found.items
	mut highlights := []DocumentHighlight{cap: items.len}
	mut cursor := point.view.text.cursor(s.documents.encoding)
	for item in items {
		span := item.range
		range := cursor.range_at(span.start, span.end)!
		highlights << DocumentHighlight.from(range, item.kind)
	}
	return Payload.from(highlights)
}

struct WorkspaceDeclaration {
	Declaration
	at     ProjectPosition
	range  Span
	member ?MemberSite
}

fn (q ProjectPosition) target(input ?DefinitionSite) ?WorkspaceDeclaration {
	site := input?
	if site is DefinitionLink {
		decl := q.project.declared(site.target.symbol)?
		return WorkspaceDeclaration{decl, q, site.source, none}
	}
	member := site as MemberSite
	owner := q.project.declared(member.body.owner.symbol())?
	return WorkspaceDeclaration{owner, q, member.selection, member}
}

fn (t WorkspaceDeclaration) declarations() ![]Declaration {
	member := t.member or { return [t.Declaration] }
	mut targets := []Declaration{}
	builds := t.builds(SearchScope.uses)!
	for i in 0 .. builds.len() {
		p := builds.project(i)!
		for symbol in p.members(member).symbols {
			if targets.any(it.symbol == symbol) { continue }
			targets << p.declared(symbol) or { continue }
		}
	}
	t.at.documents.files.poll(0)!
	return targets
}

enum SearchScope {
	uses
	hierarchy
}

type Search = Identifier | SearchScope

struct WorkspaceBuilds {
	WorkspaceRead
	base   &Project
	symbol SymbolId
	sets   Builds
	local  []&Project
}

fn (b &WorkspaceBuilds) len() int {
	return b.sets.len + b.local.len
}

fn (b WorkspaceBuilds) project(slot int) !&Project {
	mut documents := b.documents
	documents.files.poll(0)!
	if slot >= b.sets.len { return b.local[slot - b.sets.len] }
	snapshot := documents.build(b.sets[slot], b.base)!
	snapshot.declared(b.symbol) or { return error('stale declaration') }
	return snapshot
}

fn (b WorkspaceBuilds) collect[T](mut visitor T) ! {
	for slot in 0 .. b.len() {
		visitor.collect(b.project(slot)!)!
	}
}

fn (t WorkspaceDeclaration) builds(search Search) !WorkspaceBuilds {
	mut documents := t.at.documents
	base := t.at.project
	full := search is SearchScope && search == .hierarchy
	local := !full && t.local_search(base)
	scope := if local { WorkspaceScope.dependencies } else { .consumers }
	mut read := WorkspaceRead{ documents: documents }
	if !local || search is Identifier { read = documents.workspace(scope)! }
	reach := if full { none } else { Reachability.consumers }
	sets := read.graph.builds(t.source.view.uri, reach)!
	read.load(sets)!
	mut projects := t.tests(search)!
	view := documents.project_view(t.at.file)!
	if view.uri !in read.graph.files { projects << base }
	return WorkspaceBuilds{read, base, t.symbol, sets, projects}
}

struct TestMatches {
	owner FileId
	names []string
mut:
	version WorkspaceVersion
	inputs  map[FileId]ModuleInputs
}

fn (mut m TestMatches) include(uri string, read &WorkspaceRead) ! {
	mut d := read.documents
	d.files.poll(0)!
	known := d.store.find(uri, .loaded)
	content := if known != none {
		d.project_view(known)!.text.content
	} else {
		d.workspace_source.read(uri)!
	}
	if !m.names.any(Identifier.find(content, it, 0) != none) { return }
	id := known or { d.store.set_disk(uri, content)! }
	membership := read.membership(uri)!
	owner := membership.owners[m.owner] or { return }
	m.inputs[id] = membership.groups[owner.context]
}

fn (t WorkspaceDeclaration) tests(search Search) ![]&Project {
	mut d := t.at.documents
	uri := t.source.view.uri
	if d.folders.len > 0 && !d.folders.includes(uri) { return [] }
	mut names := [t.name()]
	if search is Identifier { names << search.name }
	owner := t.symbol.owner.file
	current := d.tests.version == d.workspace_version()
	covered := d.tests.owner == owner && names.all(it in d.tests.names)
	if !current || !covered {
		mut matches := TestMatches{ owner: owner, names: names }
		read := WorkspaceRead{ documents: d }
		modules := d.projects.modules()
		tests := modules.tests(uri, d.store.open_uris())!
		for test in tests { matches.include(test, &read)! }
		matches.version = d.workspace_version()
		d.tests = matches
	}
	mut projects := []&Project{}
	for id, inputs in d.tests.inputs {
		if id == t.at.file { continue }
		content := d.project_view(id)!.text.content
		found := names.any(Identifier.find(content, it, 0) != none)
		if !found { continue }
		projects << d.files.snapshot(inputs, t.at.project)!
	}
	return projects
}
