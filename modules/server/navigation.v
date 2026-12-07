module server

import modules.hir { DefinitionLink }
import modules.analysis {
	DefinitionSite,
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

fn (q ProjectPosition) site(types bool) ?DefinitionSite {
	if !types { return q.project.definition_site(q.file, q.offset) }
	link := q.project.type_definition(q.file, q.offset)?
	return link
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

fn (mut s Session) position(params PositionParams) !DocumentPosition {
	view := s.documents.view(params.text_document.uri)!
	encoding := s.documents.encoding
	offset := params.position.offset(view.text, encoding)!
	source := s.documents.files.source(view)!
	return DocumentPosition{source, offset, encoding}
}

fn (p DocumentPosition) location[T](link DefinitionLink,
	source Source) !Payload {
	hit := Destination{link.target, source}
	origin := p.Source.range(link.source, p.encoding)!
	target := NavigationTarget{hit, p.encoding, origin}
	return Payload.from([T.at(target)!]!)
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
	types := request.method == 'textDocument/typeDefinition'
	mut d := &s.documents
	links := if types { s.type_definition_links } else { s.definition_links }
	if links { return point.definitions[LocationLink](types, mut d) }
	return point.definitions[Location](types, mut d)
}

fn (p DocumentPosition) definitions[T](types bool, mut d Documents) !Payload {
	if !types {
		if local := p.Source.local(p.offset, d.files.Control) {
			return p.location[T](local.link, p.Source)
		}
	}
	at := p.resolve(mut d)!
	site := at.site(types) or { return Payload{} }
	if site is hir.DefinitionLink {
		file := site.target.symbol.owner.file
		source := at.project.source(file) or { return Payload{} }
		return p.location[T](site, source)
	}
	target := at.target(site) or { return Payload{} }
	origin := p.Source.range(target.range, p.encoding)!
	decls := target.declarations(mut d)!
	if decls.len == 0 { return Payload{} }
	mut hits := []T{cap: decls.len}
	for decl in decls {
		hit := NavigationTarget{decl.Destination, p.encoding, origin}
		hits << T.at(hit)!
	}
	sort_unique(mut hits)
	return Payload.from(hits)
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
		s.control.poll(0)!
		decl := project.declared(id.symbol()) or { continue }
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

fn (mut s Session) prepare_hierarchy(request Call) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	mut d := &s.documents
	at := point.resolve(mut d)!
	project, file := at.project, at.file
	format := HierarchyFormat{point.encoding, point.view.uri, request.Control}
	if request.method != prepare_calls_method {
		typ := project.hierarchy_type(file, at.offset) or { return Payload{} }
		return Payload.from([format.item(typ.Declaration)!])
	}
	target := at.target(at.site(false)) or { return Payload{} }
	mut items := []lsp.HierarchyItem{}
	for decl in target.declarations(mut d)! {
		if !decl.item.is_function() { continue }
		local := project.source(decl.symbol.owner.file) != none
		uri := if local { format.anchor } else { decl.source.view.uri }
		context := HierarchyFormat{ ...format, anchor: uri }
		items << context.item(decl)!
	}
	if items.len == 0 { return Payload{} }
	return Payload.from(items)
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
	uses_callers := incoming || decl.item.is_template()
	if uses_callers && !decl.local_search(project) {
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
		request.poll(0)!
		target := project.declared(owner.symbol()) or { continue }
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
	contents := format.describe(hover.Description, hover.module_path)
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
