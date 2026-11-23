module server

import modules.hir { DefinitionLink }
import modules.analysis { Project, Source }
import modules.lsp { Location, LocationLink, MarkupContent, PositionParams }
import modules.rpc { Fault, Payload, Request }
import modules.text { Encoding }
import modules.vfs { FileId }

struct ProjectPosition {
	project &Project
	file    FileId
	offset  int
}

fn (p ProjectPosition) report(source Source, link DefinitionLink) !DefinitionReport {
	target := p.project.source(link.target.symbol.owner.file) or {
		return error('missing target document')
	}
	return DefinitionReport{source, target, link}
}

struct DocumentPosition {
	Source
	offset int
}

fn (p DocumentPosition) resolve(mut d Documents) !ProjectPosition {
	project := d.project(p.view)!
	return ProjectPosition{project, p.view.id, p.offset}
}

fn (mut s Session) position[T](params T) !DocumentPosition {
	view := s.documents.view(params.text_document.uri)!
	offset := params.position.offset(view.text, s.documents.encoding) or {
		return Fault{.invalid_params, err.msg()}
	}
	source := s.documents.files.source(view)!
	return DocumentPosition{source, offset}
}

struct DefinitionReport {
	origin Source
	target Source
	link   DefinitionLink
}

fn (r DefinitionReport) encode(links bool, encoding Encoding) !Payload {
	link := r.link
	selection := r.target.range(link.target.selection, encoding)!
	uri := r.target.view.uri
	if !links { return Payload.from([Location{uri, selection}]) }
	origin := r.origin.range(link.source, encoding)!
	range := r.target.range(link.target.range, encoding)!
	return Payload.from([LocationLink{origin, uri, range, selection}])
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
	encoding := s.documents.encoding
	if local := point.Source.local(point.offset, s.documents.files.Control) {
		report := DefinitionReport{point.Source, point.Source, local.link}
		return report.encode(s.definition_links, encoding)
	}
	query := point.resolve(mut s.documents)!
	project := query.project
	link := project.definition(query.file, query.offset) or { return Payload{} }
	report := query.report(point.Source, link)!
	return report.encode(s.definition_links, encoding)
}

fn (mut s Session) type_definition(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	query := point.resolve(mut s.documents)!
	project := query.project
	link := project.type_definition(query.file, query.offset) or {
		return Payload{}
	}
	report := query.report(point.Source, link)!
	return report.encode(s.type_definition_links, s.documents.encoding)
}

fn (mut s Session) hover(request Request) !Payload {
	params := request.arguments[PositionParams]()!
	point := s.position(params)!
	control := s.documents.files.Control
	hover := if local := point.Source.local(point.offset, control) {
		local.hover()
	} else {
		query := point.resolve(mut s.documents)!
		query.project.hover(query.file, query.offset) or { return Payload{} }
	}
	source := point.Source
	range := source.range(hover.range, s.documents.encoding)!
	contents := MarkupContent.new(s.hover_format, hover.signature(),
		hover.documentation())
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
	hints := project.parameter_hints(view.id, span)!
	s.refresh.observe(hint_refresh)
	mut result := []lsp.InlayHint{cap: hints.len}
	mut cursor := view.text.cursor(encoding)
	for hint in hints {
		position := cursor.advance(hint.offset)!
		result << lsp.InlayHint{ position: position, label: hint.name + ':' }
	}
	return Payload.from(result)
}
