module server

import modules.hir { DefinitionLink }
import modules.analysis { Destination, Project, Source }
import modules.lsp {
	HierarchyItem,
	Location,
	LocationLink,
	MarkupContent,
	MarkupKind,
	PositionParams,
}
import modules.rpc { ArrayOutput, Fault, Payload, Request }
import modules.text { Encoding, Range }
import modules.resolve { HierarchyDirection }
import modules.vfs { FileId }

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

fn (p DocumentPosition) location(link DefinitionLink, source Source, links bool) !Payload {
	hit := Destination{source, link.target}
	if !links {
		location := Location.from(hit, p.encoding)!
		return Payload.from([location]!)
	}
	origin := p.Source.range(link.source, p.encoding)!
	location := LocationLink.from(hit, origin, p.encoding)!
	return Payload.from([location]!)
}

fn (mut s Session) document_links(request Request) !Payload {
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

fn (mut s Session) definition(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	mut links := s.definition_links
	source := point.Source
	control := s.documents.files.Control
	mut lookup := Project.definition
	if request.method == 'textDocument/typeDefinition' {
		lookup = Project.type_definition
		links = s.type_definition_links
	} else if local := source.local(point.offset, control) {
		return point.location(local.link, source, links)
	}
	at := point.resolve(mut s.documents)!
	link := lookup(at.project, at.file, at.offset) or { return Payload{} }
	owner := link.target.symbol.owner.file
	target := at.project.source(owner) or { return error('missing target') }
	return point.location(link, target, links)
}

fn (mut s Session) implementations(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	base := s.documents.project(point.view)!
	query := base.implementation_at(point.view.id, point.offset) or {
		return Payload.from([]Location{})
	}
	project := s.documents.workspace_project(point.view, base)!
	encoding := point.encoding
	mut origin := ?Range(none)
	if s.implementation_links {
		origin = point.Source.range(query.source, encoding)!
	}
	mut out := ArrayOutput{}
	for id in project.implementations(query)! {
		s.documents.files.check()!
		hit := project.declaration(id) or { continue }
		start := origin or {
			out.write(Location.from(hit, encoding)!)
			continue
		}
		out.write(LocationLink.from(hit, start, encoding)!)
	}
	return out.finish()
}

fn (mut s Session) prepare_hierarchy(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	project := s.documents.project(point.view)!
	typ := project.hierarchy_type(point.view.id, point.offset) or {
		return Payload{}
	}
	item := HierarchyItem.from(typ, point.encoding, point.view.uri)!
	return Payload.from([item])
}

fn (mut s Session) hierarchy(request Request) !Payload {
	params := request.arguments[lsp.HierarchyParams]()!
	item := params.validated() or {
		return Fault{.invalid_params, err.msg()}
	}
	anchor := item.data
	view := s.documents.view(anchor)!
	base := s.documents.project(view)!
	project := s.documents.workspace_project(view, base)!
	uri := s.documents.uri(item.uri)!
	id := s.documents.store.id(uri) or { return Payload{} }
	source := project.source(id) or { return Payload{} }
	encoding := s.documents.encoding
	root := item.resolve(project, source, encoding) or { return Payload{} }
	supers := request.method == 'typeHierarchy/supertypes'
	direction := if supers { HierarchyDirection.supertypes } else { .subtypes }
	mut items := ArrayOutput{}
	for owner in root.related(direction)! {
		s.documents.files.check()!
		decl := project.type_declaration(owner) or { continue }
		items.write(HierarchyItem.from(decl, encoding, anchor)!)
	}
	return items.finish()
}

fn (mut s Session) hover(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	format := s.hover_format
	if local := point.Source.local(point.offset, s.documents.files.Control) {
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
	contents := MarkupContent.new(format, hover.display(), hover.documentation())
	return Payload.from(lsp.Hover{contents, range})
}

fn (mut s Session) signature_help(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!

	source := point.Source
	control := s.documents.files.Control
	site := source.call(point.offset, control) or { return Payload{} }
	query := point.resolve(mut s.documents)!
	signature := query.project.signature(site) or {
		return Payload{}
	}
	return Payload.from(s.signature_options.report(signature))
}

fn (mut s Session) inlay_hints(request Request) !Payload {
	params := request.arguments[lsp.DocumentRangeParams]()!
	view := s.documents.view(params.text_document.uri)!
	encoding := s.documents.encoding
	span := params.range.span(view.text, encoding)!
	if span.start == span.end { return Payload.from([]lsp.InlayHint{}) }
	project := s.documents.project(view)!
	hints := project.inlay_hints(view.id, span)!
	s.refresh.observe(hint_refresh)
	mut result := []lsp.InlayHint{cap: hints.len}
	mut cursor := view.text.cursor(encoding)
	for hint in hints {
		position := cursor.advance(hint.offset)!
		result << lsp.InlayHint.from(position, hint)
	}
	return Payload.from(result)
}
