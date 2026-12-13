module server

import modules.ast { ImportPath, Imports }
import modules.hir { DefinitionLink, Span }
import modules.analysis {
	CallDirection,
	CallHierarchy,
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
import modules.vfs { FileId, View }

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
	target := context.import_uri(name) or {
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
mut:
	hits []T
}

fn (mut s ImplementationSearch[T]) collect(project &Project,
	query ImplementationQuery) ! {
	point := s.DocumentPosition
	origin := point.origin[T](query.source)!
	for id in project.implementations(query)! {
		s.documents.files.poll(0)!
		decl := project.declared(id.symbol()) or { continue }
		s.hits << point.locate[T](decl.Destination, origin)!
	}
}

fn (p DocumentPosition) implementations[T]() ![]T {
	mut documents := p.documents
	file := p.view.id
	local := documents.local_workspace()
	base := local.focus(p.view)!
	candidate := base.implementation_at(file, p.offset)
	owners := local.graph.membership(p.view.uri).slots
	if candidate == none && owners.len <= 1 { return [] }
	read := documents.workspace(.consumers)!
	sets := read.graph.builds(p.view.uri, none)!
	read.load(sets)!
	mut search := ImplementationSearch[T]{p, []}
	if sets.len == 0 {
		query := candidate or { return [] }
		search.collect(base, query)!
		return search.hits
	}
	for modules in sets {
		project := documents.build(modules, base)!
		query := project.implementation_at(file, p.offset) or { continue }
		search.collect(project, query)!
	}
	sort_unique(mut search.hits)
	return search.hits
}

const prepare_calls_method = 'textDocument/prepareCallHierarchy'
const incoming_calls_method = 'callHierarchy/incomingCalls'
const outgoing_calls_method = 'callHierarchy/outgoingCalls'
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
	target WorkspaceDeclaration
}

fn (mut s Session) hierarchy(request Call) !Payload {
	params := request.arguments[lsp.HierarchyParams]()!
	node := params.validated() or {
		return Fault{.invalid_params, err.msg()}
	}
	mut d := &s.documents
	view := d.view(node.uri)!
	uri := node.data or { view.uri }
	anchor := if uri == view.uri { view } else { d.view(uri)! }
	mut project := d.project(anchor)!
	if project.source(view.id) == none { project = d.project(view)! }
	start := node.selection.start
	offset := view.text.offset(start, d.encoding) or { return Payload{} }
	at := ProjectPosition{d, project, view.id, offset}
	format := HierarchyFormat{d.encoding, anchor.uri, request.Control}
	query := at.hierarchy(node, format) or { return Payload{} }
	return match request.method {
		incoming_calls_method { query.related_calls(.incoming) }
		outgoing_calls_method { query.related_calls(.outgoing) }
		supertypes_method { query.related_types(.supertypes) }
		else { query.related_types(.subtypes) }
	}
}

fn (at ProjectPosition) hierarchy(node lsp.HierarchyItem,
	format HierarchyFormat) ?HierarchyQuery {
	source := at.project.source(at.file)?
	decl := source.declaration_at(at.offset)?
	current := format.item(decl) or { return none }
	if current.HierarchySymbol != node.HierarchySymbol { return none }
	if current.range != node.range { return none }
	if current.selection != node.selection { return none }
	target := WorkspaceDeclaration{decl, at, decl.selection, none}
	return HierarchyQuery{format, target}
}

fn (q HierarchyQuery) related_calls(direction CallDirection) !Payload {
	root := q.target.Declaration
	if !root.item.is_function() { return Payload{} }
	mut calls := CallHierarchy{ root: root, direction: direction }
	if direction == .outgoing && !root.item.is_template() {
		calls.collect(q.target.at.project)!
	} else {
		builds := q.target.builds(SearchScope.uses)!
		builds.collect(mut calls)!
	}
	groups := calls.finish()
	return match direction {
		.incoming { q.calls[lsp.IncomingCall](groups) }
		.outgoing { q.calls[lsp.OutgoingCall](groups) }
	}
}

struct RelatedTypes {
	HierarchyQuery
	direction HierarchyDirection
mut:
	seen  map[FileId]map[int]bool
	items ArrayOutput
}

fn (mut r RelatedTypes) collect(project &Project) ! {
	root := project.type_declaration(r.target.symbol.owner) or { return }
	for owner in root.related(r.direction)! {
		r.control.poll(0)!
		if owner.ordinal in r.seen[owner.file] { continue }
		r.seen[owner.file][owner.ordinal] = true
		target := project.declared(owner.symbol()) or { continue }
		r.items.write(r.item(target)!)
	}
}

fn (q HierarchyQuery) related_types(via HierarchyDirection) !Payload {
	builds := q.target.builds(SearchScope.hierarchy)!
	mut result := RelatedTypes{ HierarchyQuery: q, direction: via }
	builds.collect(mut result)!
	return result.items.finish()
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
