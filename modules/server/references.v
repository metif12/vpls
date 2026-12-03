module server

import modules.analysis { Project, References, Source }
import modules.hir { Occurrence }
import modules.sequence { deduplicate }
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
	symbol := link.target.symbol
	owner := snapshot.source(symbol.owner.file) or { return [] }
	item := owner.index().item(symbol.owner) or { return [] }
	mut locations := []Location{}
	if symbol.kind != .declaration || item.module_local() {
		found := snapshot.references(query.file, query.offset)
		r.append_project(snapshot, found, mut locations)!
		locations.sort_with_compare(compare_locations)
		return locations
	}
	read := d.workspace()!
	view := d.project_view(query.file)!
	if view.uri !in read.graph.headers {
		found := snapshot.declaration_references(symbol)
		r.append_project(snapshot, found, mut locations)!
	}
	for context in read.graph.contexts {
		modules := context.reachable(owner.view.uri, .consumers) or { continue }
		project := read.project(modules, snapshot, mut d)!
		found := project.declaration_references(symbol)
		r.append_project(project, found, mut locations)!
	}
	locations.sort_with_compare(compare_locations)
	deduplicate(mut locations)
	return locations
}

fn compare_locations(left &Location, right &Location) int {
	order := left.uri.compare(right.uri)
	if order != 0 {
		return order
	}
	a, b := left.range, right.range
	start := a.start.compare(b.start)
	return if start != 0 { start } else { a.end.compare(b.end) }
}
