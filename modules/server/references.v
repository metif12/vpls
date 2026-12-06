module server

import modules.analysis { Declaration, Project, References, Source }
import modules.hir { Occurrence, Span }
import modules.project { Reachability }
import modules.sequence { sort_unique }
import modules.text { Encoding }
import modules.lsp { DocumentHighlight, Location, PositionParams }
import modules.rpc { Payload }

interface DeclarationConsumer {
mut:
	collect(snapshot &Project, decl Declaration) !
}

fn (mut s Session) references(request Call) !Payload {
	params := request.arguments[lsp.ReferenceParams]()!
	point := s.position(params.PositionParams)!
	include := params.context.include_declaration
	mut d := &s.documents
	if local := point.Source.local(point.offset, request.Control) {
		found := local.site.occurrences(request.Control)!
		mut hits := ReferenceLocations{ encoding: d.encoding, include: include }
		hits.append_file(point.Source, found.items)!
		return Payload.from(hits.locations)
	}
	query := point.resolve(mut d)!
	return Payload.from(query.references(include, mut d)!)
}

fn (q ProjectPosition) references(include bool, mut d Documents) ![]Location {
	mut hits := ReferenceLocations{ encoding: d.encoding, include: include }
	target := q.declaration() or {
		found := q.project.references(q.file, q.offset)
		hits.append_project(q.project, found)!
		sort_unique(mut hits.locations)
		return hits.locations
	}
	if target.item.module_local() {
		hits.collect(q.project, target.Declaration)!
	} else {
		read := d.workspace()!
		target.search(read, mut d, mut hits)!
	}
	sort_unique(mut hits.locations)
	return hits.locations
}

fn (mut s Session) document_highlights(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	control := request.Control
	source := point.Source
	items := if local := source.local(point.offset, control) {
		local.site.occurrences(control)!.items
	} else {
		query := point.resolve(mut s.documents)!
		found := query.project.references(query.file, query.offset)
		found.in_file(query.file).items
	}
	mut highlights := []DocumentHighlight{cap: items.len}
	mut cursor := source.view.text.cursor(point.encoding)
	for item in items {
		span := item.range
		range := cursor.range_at(span.start, span.end)!
		highlights << DocumentHighlight.from(range, item.kind)
	}
	return Payload.from(highlights)
}

struct ReferenceLocations {
	include  bool
	encoding Encoding
mut:
	locations []Location
}

fn (mut r ReferenceLocations) append_file(source Source,
	references []Occurrence) ! {
	mut cursor := source.view.text.cursor(r.encoding)
	for reference in references {
		if !r.include && reference.kind == .declaration { continue }
		span := reference.range
		range := cursor.range_at(span.start, span.end)!
		r.locations << Location{source.view.uri, range}
	}
}

fn (mut r ReferenceLocations) append_project(snapshot &Project,
	found References) ! {
	for group in found.by_file() {
		source := snapshot.source(group[0].file) or { continue }
		r.append_file(source, group)!
	}
}

fn (mut r ReferenceLocations) collect(snapshot &Project, decl Declaration) ! {
	found := snapshot.declaration_references(decl.symbol)
	r.append_project(snapshot, found)!
}

struct WorkspaceDeclaration {
	Declaration
	at    ProjectPosition
	range Span
}

fn (q ProjectPosition) declaration() ?WorkspaceDeclaration {
	link := q.project.definition(q.file, q.offset)?
	decl := q.project.declared(link.target.symbol)?
	return WorkspaceDeclaration{decl, q, link.source}
}

fn (target WorkspaceDeclaration) search(read WorkspaceRead,
	mut d Documents, mut results DeclarationConsumer) ! {
	base := target.at.project
	view := d.project_view(target.at.file)!
	if view.uri !in read.graph.files {
		results.collect(base, target.Declaration)!
	}
	uri := target.source.view.uri
	sets := read.graph.builds(uri, Reachability.consumers)
	read.load(sets, mut d)!
	for modules in sets {
		snapshot := d.build(modules, base)!
		decl := snapshot.declared(target.symbol) or {
			return error('stale declaration')
		}
		results.collect(snapshot, decl)!
	}
	d.files.check()!
}
