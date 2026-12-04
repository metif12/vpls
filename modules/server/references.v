module server

import modules.analysis { Declaration, Project, References, Source }
import modules.hir { Occurrence, Span }
import modules.sequence { sort_unique }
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
	for group in found.by_file() {
		source := snapshot.source(group[0].file) or { continue }
		r.append_file(source, group, mut output)!
	}
}

fn (r ReferenceOptions) execute(mut d Documents,
	query ProjectPosition) ![]Location {
	snapshot := query.project
	mut hits := ReferenceLocations{ options: r }
	if target := query.declaration() {
		if target.item.module_local() {
			hits.collect(snapshot, target.Declaration)!
		} else {
			read := d.workspace()!
			target.search(read, mut d, mut hits)!
		}
	} else {
		found := snapshot.references(query.file, query.offset)
		r.append_project(snapshot, found, mut hits.locations)!
	}
	sort_unique(mut hits.locations)
	return hits.locations
}

struct ReferenceLocations {
	options ReferenceOptions
mut:
	locations []Location
}

fn (mut r ReferenceLocations) collect(project &Project, decl Declaration) ! {
	found := project.declaration_references(decl.symbol)
	r.options.append_project(project, found, mut r.locations)!
}

interface DeclarationConsumer {
mut:
	collect(project &Project, decl Declaration) !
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
	for context in read.graph.contexts {
		modules := context.reachable(uri, .consumers) or { continue }
		project := read.project(modules, base, mut d)!
		decl := project.declared(target.symbol) or { return error('stale declaration') }
		results.collect(project, decl)!
	}
	d.files.check()!
}
