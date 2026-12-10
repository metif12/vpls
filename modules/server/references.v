module server

import modules.analysis {
	Declaration,
	DefinitionSite,
	Project,
}
import modules.hir { Occurrence, Occurrences, Span, DefinitionLink, SymbolId }
import modules.project { ModuleSet, Reachability }
import modules.resolve { MemberSite }
import modules.sequence { sort_unique }
import modules.vfs { FileId }
import modules.lsp { DocumentHighlight, Location, PositionParams }
import modules.rpc { Payload }

fn (mut s Session) references(request Call) !Payload {
	params := request.arguments[lsp.ReferenceParams]()!
	point := s.position(params.PositionParams)!
	mut d := &s.documents
	found := point.occurrences(none)!
	include := params.context.include_declaration
	return Payload.from(d.locations(found, include)!)
}

fn (p DocumentPosition) occurrences(file ?FileId) !Occurrences {
	mut documents := p.documents
	if local := p.Source.local(p.offset, documents.files.Control) {
		return local.site.occurrences(documents.files.Control)!.Occurrences
	}
	at := p.resolve()!
	if file != none && p.index().surface.templates.len == 0 {
		site := at.site(.symbol) or { return hir.no_occurrences }
		return at.project.references_at(at.file, site, file)
	}
	return at.occurrences(file)
}

fn (q ProjectPosition) references(include bool) ![]Location {
	mut documents := q.documents
	found := q.occurrences(none)!
	return documents.locations(found, include)
}

fn (mut d Documents) locations(found Occurrences, include bool) ![]Location {
	mut locations := []Location{cap: found.items.len}
	for group in found.by_file() {
		view := d.project_view(group[0].file)!
		mut cursor := view.text.cursor(d.encoding)
		for use in group {
			if !include && use.kind == .declaration { continue }
			range := cursor.range(use.range.start, use.range.end)!
			locations << Location{view.uri, range}
		}
	}
	sort_unique(mut locations)
	return locations
}

fn (q ProjectPosition) occurrences(file ?FileId) !Occurrences {
	mut documents := q.documents
	base := q.project
	site := q.site(.symbol) or { return hir.no_occurrences }
	mut items := []Occurrence{}
	target := q.target(site) or {
		return base.references_at(q.file, site, file)
	}
	builds := target.builds(none)!
	for i in 0 .. builds.len {
		snapshot := builds.project(i)!
		found := snapshot.references_at(q.file, site, file)
		documents.files.poll(0)!
		if builds.len == 1 { return found }
		items << found.items
	}
	documents.files.poll(0)!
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
	builds := t.builds(none)!
	for i in 0 .. builds.len {
		p := builds.project(i)!
		for symbol in p.members(member).symbols {
			if targets.any(it.symbol == symbol) { continue }
			targets << p.declared(symbol) or { continue }
		}
	}
	t.at.documents.files.poll(0)!
	return targets
}

struct WorkspaceBuilds {
	documents &Documents @[required]
	base      &Project
	symbol    SymbolId
	sets      []ModuleSet
	len       int
}

fn (b WorkspaceBuilds) project(slot int) !&Project {
	mut documents := b.documents
	set := b.sets[slot] or { return b.base }
	snapshot := documents.build(set, b.base)!
	snapshot.declared(b.symbol) or { return error('stale declaration') }
	return snapshot
}

fn (t WorkspaceDeclaration) builds(read ?WorkspaceRead) !WorkspaceBuilds {
	mut documents := t.at.documents
	base := t.at.project
	if read == none && t.local_search(base) {
		return WorkspaceBuilds{documents, base, t.symbol, [], 1}
	}
	scope := read or { documents.workspace()! }
	view := documents.project_view(t.at.file)!
	detached := view.uri !in scope.graph.files
	uri := t.source.view.uri
	sets := scope.graph.builds(uri, Reachability.consumers)
	scope.load(sets)!
	count := sets.len + int(detached)
	return WorkspaceBuilds{documents, base, t.symbol, sets, count}
}
