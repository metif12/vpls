module server

import modules.hir { DefinitionLink }
import modules.analysis {
	Declaration,
	Destination,
	ImplementationQuery,
	Project,
	Source,
}
import modules.lsp {
	HierarchyFormat,
	Location,
	LocationLink,
	MarkupContent,
	MarkupKind,
	NavigationTarget,
	PositionParams,
}
import modules.rpc { ArrayOutput, Fault, Payload }
import modules.text { Encoding }
import modules.resolve { HierarchyDirection }
import modules.sequence { sort_unique }
import modules.task { Control }
import modules.vfs { FileId, Store, View }

struct ProjectPosition {
	project &Project
	file    FileId
	offset  int
}

struct DocumentPosition {
	Source
	offset   int
	encoding Encoding
}

fn (p DocumentPosition) resolve(mut d Documents) !ProjectPosition {
	project := d.project(p.view)!
	return ProjectPosition{project, p.view.id, p.offset}
}

fn (mut s Session) position[T](params T) !DocumentPosition {
	view := s.documents.view(params.text_document.uri)!
	encoding := s.documents.encoding
	offset := params.position.offset(view.text, encoding) or {
		return Fault{.invalid_params, err.msg()}
	}
	source := s.documents.files.source(view)!
	return DocumentPosition{source, offset, encoding}
}

fn (p DocumentPosition) location(link DefinitionLink, source Source,
	links bool) !Payload {
	hit := Destination{link.target, source}
	mut origin := text.Range{}
	if links { origin = p.Source.range(link.source, p.encoding)! }
	target := NavigationTarget{hit, p.encoding, origin}
	if !links {
		location := Location.at(target)!
		return Payload.from([location]!)
	}
	location := LocationLink.at(target)!
	return Payload.from([location]!)
}

fn (mut s Session) document_links(request Call) !Payload {
	params := request.arguments[lsp.DocumentParams]()!
	view := s.documents.view(params.text_document.uri)!
	project := s.documents.project(view)!
	imports := project.import_links(view.id)!
	mut links := []lsp.DocumentLink{cap: imports.len}
	for link in imports {
		span := link.range
		range := view.text.range(span.start, span.end, s.documents.encoding)!
		links << lsp.DocumentLink{range, link.target}
	}
	return Payload.from(links)
}

fn (mut s Session) definition(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	mut links := s.definition_links
	source := point.Source
	mut lookup := Project.definition
	if request.method == 'textDocument/typeDefinition' {
		lookup = Project.type_definition
		links = s.type_definition_links
	} else if local := source.local(point.offset, request.Control) {
		return point.location(local.link, source, links)
	}
	at := point.resolve(mut s.documents)!
	link := lookup(at.project, at.file, at.offset) or { return Payload{} }
	owner := link.target.symbol.owner.file
	target := at.project.source(owner) or { return error('missing target') }
	return point.location(link, target, links)
}

fn (mut s Session) implementations(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	if s.implementation_links {
		links := point.implementations[LocationLink](mut s.documents)!
		return Payload.from(links)
	}
	hits := point.implementations[Location](mut s.documents)!
	return Payload.from(hits)
}

struct ImplementationSearch[T] {
	DocumentPosition
	control Control
mut:
	hits []T
}

fn (mut s ImplementationSearch[T]) collect(project &Project,
	query ImplementationQuery) ! {
	range := s.Source.range(query.source, s.encoding)!
	for id in project.implementations(query)! {
		s.control.check()!
		decl := project.declaration(id) or { continue }
		target := NavigationTarget{decl.Destination, s.encoding, range}
		s.hits << T.at(target)!
	}
}

fn (p DocumentPosition) implementations[T](mut d Documents) ![]T {
	file := p.view.id
	read := d.workspace() or {
		local := WorkspaceRead{}.focus(p.view, mut d)!
		if local.implementation_at(file, p.offset) == none { return [] }
		return err
	}
	sets := read.graph.builds(p.view.uri, none)
	mut search := ImplementationSearch[T]{p, d.files.Control, []}
	if sets.len <= 1 {
		base := read.focus(p.view, mut d)!
		query := base.implementation_at(file, p.offset) or { return [] }
		read.load(sets, mut d)!
		project := if sets.len == 0 { base } else { d.build(sets[0], base)! }
		search.collect(project, query)!
		return search.hits
	}
	read.load(sets, mut d)!
	for modules in sets {
		project := d.build(modules, none)!
		query := project.implementation_at(file, p.offset) or { continue }
		search.collect(project, query)!
	}
	sort_unique(mut search.hits)
	return search.hits
}

const prepare_calls_method = 'textDocument/prepareCallHierarchy'
const incoming_calls_method = 'callHierarchy/incomingCalls'
const supertypes_method = 'typeHierarchy/supertypes'

fn (at ProjectPosition) hierarchy_root(calls bool) ?Declaration {
	project := at.project
	if calls {
		link := project.definition(at.file, at.offset)?
		return project.call_hierarchy(link.target.symbol)?.Declaration
	}
	return project.hierarchy_type(at.file, at.offset)?.Declaration
}

fn (mut s Session) prepare_hierarchy(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	at := point.resolve(mut s.documents)!
	calls := request.method == prepare_calls_method
	decl := at.hierarchy_root(calls) or { return Payload{} }
	format := HierarchyFormat{point.encoding, point.view.uri, request.Control}
	return Payload.from([format.item(decl)!])
}

struct HierarchyQuery {
	HierarchyFormat
	base &Project
	node lsp.HierarchyItem
	uri  string
}

fn (mut d Documents) hierarchy(request Call) !HierarchyQuery {
	params := request.arguments[lsp.HierarchyParams]()!
	item := params.validated() or { return Fault{.invalid_params, err.msg()} }
	anchor := d.view(item.data or { item.uri })!
	format := HierarchyFormat{d.encoding, anchor.uri, request.Control}
	uri := d.uri(item.uri)!
	return HierarchyQuery{format, d.project(anchor)!, item, uri}
}

fn (q HierarchyQuery) resolve(project &Project, store &Store) ?Declaration {
	source := project.source(store.id(q.uri)?)?
	node := q.node
	offset := source.view.text.offset(node.selection.start, q.encoding) or {
		return none
	}
	decl := source.declaration_at(offset)?
	current := q.item(decl) or { return none }
	if current.HierarchySymbol != node.HierarchySymbol { return none }
	if current.range != node.range { return none }
	return if current.selection == node.selection { decl } else { none }
}

fn (mut s Session) related_calls(request Call) !Payload {
	mut d := &s.documents
	query := d.hierarchy(request)!
	deps := ModuleReach{query.uri, .dependencies}
	mut project := d.workspace_project(query.anchor, query.base, deps)!
	mut decl := query.resolve(project, d.store) or { return Payload{} }
	incoming := request.method == incoming_calls_method
	if incoming && !decl.item.module_local() {
		reach := ModuleReach{query.uri, .consumers}
		project = d.workspace_project(query.anchor, project, reach)!
		decl = query.resolve(project, d.store) or { return Payload{} }
	}
	root := project.call_hierarchy(decl.symbol) or { return Payload{} }
	if incoming {
		return query.calls[lsp.IncomingCall](root.incoming()!)
	}
	return query.calls[lsp.OutgoingCall](root.outgoing()!)
}

fn (mut s Session) related_types(request Call) !Payload {
	mut d := &s.documents
	query := d.hierarchy(request)!
	project := d.workspace_project(query.anchor, query.base, none)!
	decl := query.resolve(project, d.store) or { return Payload{} }
	root := project.type_declaration(decl.symbol.owner) or { return Payload{} }
	supers := request.method == supertypes_method
	direction := if supers { HierarchyDirection.supertypes } else { .subtypes }
	mut items := ArrayOutput{}
	for owner in root.related(direction)! {
		request.check()!
		target := project.declaration(owner) or { continue }
		items.write(query.item(target)!)
	}
	return items.finish()
}

fn (mut s Session) hover(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	format := s.hover_format
	if local := point.Source.local(point.offset, request.Control) {
		typ := if local.site.has_explicit_type() {
			?string(none)
		} else if project := s.documents.project(point.view) {
			local.inferred_in(project)
		} else {
			none
		}
		return point.hover_report(local.hover(typ), format)
	}
	project := s.documents.project(point.view)!
	hover := project.hover(point.view.id, point.offset) or { return Payload{} }
	return point.hover_report(hover, format)
}

fn (p DocumentPosition) hover_report(hover analysis.Hover,
	format MarkupKind) !Payload {
	range := p.Source.range(hover.range, p.encoding)!
	contents := MarkupContent.new(format, hover.display(), hover.doc_lines())
	return Payload.from(lsp.Hover{contents, range})
}

fn (mut s Session) signature_help(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!

	source := point.Source
	site := source.call(point.offset, request.Control) or { return Payload{} }
	query := point.resolve(mut s.documents)!
	signature := query.project.signature(site) or {
		return Payload{}
	}
	return Payload.from(s.signature_options.report(signature))
}

fn (mut s Session) inlay_hints(request Call) !Payload {
	params := request.arguments[lsp.DocumentRangeParams]()!
	view := s.documents.view(params.text_document.uri)!
	encoding := s.documents.encoding
	span := params.range.span(view.text, encoding)!
	if span.start == span.end { return Payload.from([]lsp.InlayHint{}) }
	project := s.documents.project(view)!
	hints := project.inlay_hints(view.id, span)!
	s.refresh.observe(hint_refresh, .document)
	mut result := []lsp.InlayHint{cap: hints.len}
	mut cursor := view.text.cursor(encoding)
	for hint in hints {
		position := cursor.advance(hint.offset)!
		result << lsp.InlayHint.from(position, hint)
	}
	return Payload.from(result)
}
