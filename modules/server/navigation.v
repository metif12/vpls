module server

import modules.ast { ImportPath, Imports }
import modules.hir { DefinitionLink, Span }
import modules.analysis {
	DefinitionSite,
	Declaration,
	Destination,
	ImplementationQuery,
	Project,
	Source,
}
import modules.lsp {
	DocumentLink,
	FileAnchor,
	HierarchyFormat,
	InputRange,
	Location,
	LocationLink,
	MarkupKind,
	PositionParams,
}
import modules.rpc { ArrayOutput, Fault, Payload }
import modules.text { Encoding, Range }
import modules.resolve { HierarchyDirection }
import modules.sequence { sort_unique }
import modules.task { Control }
import modules.vfs { FileId, View }
import modules.project as workspace

struct ProjectPosition {
	documents &Documents @[required]
	project   &Project
	file      FileId
	offset    int
}

struct DocumentPosition {
	Source
	offset    int
	documents &Documents @[required]
}

fn (p DocumentPosition) local_binding() ?analysis.Resolved {
	projects := analysis.LocalProjects(p.documents)
	return p.Source.local(p.offset, projects, p.documents.files.Control)
}

fn (p DocumentPosition) resolve() !ProjectPosition {
	mut documents := p.documents
	project := documents.project(p.view)!
	return ProjectPosition{documents, project, p.view.id, p.offset}
}

fn (mut s Session) position(params PositionParams) !DocumentPosition {
	view := s.documents.view(params.text_document.uri)!
	encoding := s.documents.encoding
	offset := params.position.offset(view.text, encoding)!
	source := s.documents.files.source(view)!
	return DocumentPosition{source, offset, &s.documents}
}

fn (p DocumentPosition) origin[T](span Span) !Range {
	$if T is lsp.LocationLink {
		return p.Source.range(span, p.documents.encoding)
	}
	return Range{}
}

fn (p DocumentPosition) locate[T](hit Destination, origin Range) !T {
	source := hit.source
	uri := source.view.uri
	selection := source.range(hit.selection, p.documents.encoding)!
	$if T is lsp.LocationLink {
		mut full := selection
		if hit.range != hit.selection {
			full = source.range(hit.range, p.documents.encoding)!
		}
		return T{origin, uri, full, selection}
	} $else {
		return T{uri, selection}
	}
}

fn (p DocumentPosition) single[T](link DefinitionLink,
	to Source) !Payload {
	hit := Destination{link.target, to}
	origin := p.origin[T](link.source)!
	return Payload.from([p.locate[T](hit, origin)!]!)
}

fn (mut s Session) document_links(request Call) !Payload {
	params := request.arguments[lsp.DocumentParams]()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	tree := d.files.import_tree(view)!
	anchor := FileAnchor{view.id, view.revision}
	mut links := ArrayOutput{}
	mut cursor := view.text.cursor(d.encoding)
	for path in Imports.from(tree.root()) {
		request.poll(0)!
		range := cursor.range(path.start, path.last.end)!
		links.write(DocumentLink[Range]{ range: range, data: anchor })
	}
	return links.finish()
}

fn (mut s Session) resolve_link(request Call) !Payload {
	link := request.arguments[DocumentLink[InputRange]]()!
	invalid := Fault{.invalid_params, 'invalid document link'}
	range := link.range.range() or { return invalid }
	if link.target != none { return request.params or { return invalid } }
	anchor := link.data or { return invalid }
	mut d := &s.documents
	view := d.snapshot(anchor)!
	encoding := d.encoding
	start := view.text.offset(range.start, encoding) or { return invalid }
	tree := d.files.import_tree(view)!
	path := ImportPath.at(tree, start) or { return invalid }
	expected := view.text.range(path.start, path.last.end, encoding)!
	if range != expected { return invalid }
	context := d.module_context(view.uri)!
	name := path.borrowed_text()
	target := context.import_uri(view.uri, name) or {
		return Fault{.request_failed, 'import target is unavailable'}
	}
	resolved := DocumentLink[Range]{range, target, anchor, link.tooltip}
	return Payload.from(resolved)
}

enum Lookup {
	symbol
	typ
	implementation
}

fn (q ProjectPosition) site(lookup Lookup) ?DefinitionSite {
	if lookup == .typ {
		link := q.project.type_definition(q.file, q.offset)?
		return link
	}
	return q.project.definition_site(q.file, q.offset)
}

const goto_declaration = 'textDocument/declaration'
const goto_type = 'textDocument/typeDefinition'
const goto_impl = 'textDocument/implementation'

fn (mut s Session) navigate(request Call) !Payload {
	point := s.position(request.arguments[PositionParams]()!)!
	links := s.navigation
	query, support := match request.method {
		goto_declaration { Lookup.symbol, links.declaration }
		goto_type { Lookup.typ, links.type_definition }
		goto_impl { Lookup.implementation, links.implementation }
		else { Lookup.symbol, links.definition }
	}
	if support.link_support {
		return point.find[LocationLink](query)
	}
	return point.find[Location](query)
}

fn (point DocumentPosition) find[T](kind Lookup) !Payload {
	if kind == .implementation {
		hits := point.implementations[T]()!
		return Payload.from(hits)
	}
	if kind == .symbol {
		if local := point.local_binding() {
			return point.single[T](local.link, point.Source)
		}
	}
	at := point.resolve()!
	site := at.site(kind) or { return Payload{} }
	if site is DefinitionLink {
		file := site.target.symbol.owner.file
		source := at.project.source(file) or { return Payload{} }
		return point.single[T](site, source)
	}
	target := at.target(site) or { return Payload{} }
	decls := target.declarations()!
	if decls.len == 0 { return Payload{} }
	origin := point.origin[T](target.range)!
	mut hits := decls.map(point.locate[T](it.Destination, origin)!)
	sort_unique(mut hits)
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
	point := s.DocumentPosition
	origin := point.origin[T](query.source)!
	for id in project.implementations(query)! {
		s.control.poll(0)!
		decl := project.declared(id.symbol()) or { continue }
		s.hits << point.locate[T](decl.Destination, origin)!
	}
}

fn (p DocumentPosition) implementations[T]() ![]T {
	mut documents := p.documents
	file := p.view.id
	read := documents.workspace() or {
		local := WorkspaceRead{ documents: documents }
		project := local.focus(p.view)!
		if project.implementation_at(file, p.offset) == none { return [] }
		return err
	}
	sets := read.graph.builds(p.view.uri, none)
	mut search := ImplementationSearch[T]{p, documents.files.Control, []}
	if sets.len <= 1 {
		base := read.focus(p.view)!
		query := base.implementation_at(file, p.offset) or { return [] }
		read.load(sets)!
		mut project := base
		if sets.len == 1 { project = documents.build(sets[0], base)! }
		search.collect(project, query)!
		return search.hits
	}
	read.load(sets)!
	for modules in sets {
		project := documents.build(modules, none)!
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
	point := s.position(request.arguments[PositionParams]()!)!
	mut d := &s.documents
	at := point.resolve()!
	project, file := at.project, at.file
	format := HierarchyFormat{d.encoding, point.view.uri, request.Control}
	if request.method != prepare_calls_method {
		typ := project.hierarchy_type(file, at.offset) or { return Payload{} }
		return Payload.from([format.item(typ.Declaration)!])
	}
	target := at.target(at.site(.symbol)) or { return Payload{} }
	mut items := []lsp.HierarchyItem{}
	for decl in target.declarations()! {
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
	documents &Documents
	node      lsp.HierarchyItem
	uri       string
mut:
	project &Project
}

fn (mut d Documents) hierarchy(request Call) !HierarchyQuery {
	params := request.arguments[lsp.HierarchyParams]()!
	item := params.validated() or { return Fault{.invalid_params, err.msg()} }
	anchor := d.view(item.data or { item.uri })!
	format := HierarchyFormat{d.encoding, anchor.uri, request.Control}
	uri := d.uri(item.uri)!
	return HierarchyQuery{format, d, item, uri, d.project(anchor)!}
}

fn (mut q HierarchyQuery) expand(reach ?workspace.Reachability) ! {
	mut d := q.documents
	if reach == ?workspace.Reachability(.dependencies) {
		file := d.store.id(q.uri)
		if file != none && q.project.source(file) != none { return }
	}
	read := d.workspace()!
	if q.anchor !in read.graph.files { return }
	context := read.graph.context(q.anchor) or {
		return Fault{.request_failed, 'ambiguous module build context'}
	}
	modules := if direction := reach {
		context.reachable(q.uri, direction) or { return }
	} else {
		context.modules
	}
	read.load([modules])!
	q.project = d.build(modules, q.project)!
}

fn (q HierarchyQuery) resolve() ?Declaration {
	source := q.project.source(q.documents.store.id(q.uri)?)?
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
	mut query := s.documents.hierarchy(request)!
	query.expand(workspace.Reachability.dependencies)!
	mut decl := query.resolve() or { return Payload{} }
	incoming := request.method == incoming_calls_method
	uses_callers := incoming || decl.item.is_template()
	if uses_callers && !decl.local_search(query.project) {
		query.expand(workspace.Reachability.consumers)!
		decl = query.resolve() or { return Payload{} }
	}
	root := query.project.call_hierarchy(decl.symbol) or {
		return Payload{}
	}
	if incoming {
		return query.calls[lsp.IncomingCall](root.incoming()!)
	}
	return query.calls[lsp.OutgoingCall](root.outgoing()!)
}

fn (mut s Session) related_types(request Call) !Payload {
	mut query := s.documents.hierarchy(request)!
	query.expand(none)!
	decl := query.resolve() or { return Payload{} }
	project := query.project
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
	point := s.position(request.arguments[PositionParams]()!)!
	format := s.hover_format
	if local := point.local_binding() {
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
	range := p.Source.range(hover.range, p.documents.encoding)!
	contents := format.describe(hover.Description, hover.module_path)
	return Payload.from(lsp.Hover{contents, range})
}

fn (mut s Session) signature_help(request Call) !Payload {
	point := s.position(request.arguments[PositionParams]()!)!
	source := point.Source
	site := source.call(point.offset, request.Control) or { return Payload{} }
	query := point.resolve()!
	signature := query.project.signature(site) or {
		return Payload{}
	}
	return Payload.from(s.signature_options.report(signature))
}
