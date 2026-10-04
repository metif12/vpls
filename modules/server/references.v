module server

import modules.lsp { DocumentHighlight, Location, PositionParams }
import modules.rpc { Fault, Payload, Request, Response }

fn (mut s Session) references(request Request) Response {
	fault := Fault{.invalid_params, 'expected reference parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[lsp.ReferenceParams]() or {
		return Response.failure(request.id, fault)
	}
	position := PositionParams{params.text_document, params.position}
	query := s.project_position(position) or {
		return Response.failure(request.id, err)
	}
	report := s.reference_report(query, params.context.include_declaration) or {
		return Response.failure(request.id, err)
	}
	return Response.success(request.id, report)
}

fn (s &Session) reference_report(query ProjectPosition,
	include bool) ![]Location {
	project := query.project
	references := project.references(query.file, query.offset, include)
	mut locations := []Location{cap: references.len()}
	for slot in 0 .. references.len() {
		reference := references.get(slot)
		source := project.source(reference.file) or {
			return error('missing reference document')
		}
		range := source.range(reference.range, s.documents.encoding)!
		locations << Location{source.view.uri, range}
	}
	return locations
}

fn (mut s Session) document_highlights(request Request) Response {
	fault := Fault{.invalid_params, 'expected document highlight parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[PositionParams]() or {
		return Response.failure(request.id, fault)
	}
	query := s.project_position(params) or {
		return Response.failure(request.id, err)
	}
	report := s.highlight_report(query) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (s &Session) highlight_report(query ProjectPosition) !Payload {
	project := query.project
	references := project.references(query.file, query.offset, true)
	local := references.in_file(query.file)
	source := project.source(query.file) or {
		return error('missing highlight document')
	}
	mut highlights := []DocumentHighlight{cap: local.len()}
	for slot in 0 .. local.len() {
		range := source.range(local.get(slot).range, s.documents.encoding)!
		highlights << DocumentHighlight{ range: range }
	}
	return Payload.from(highlights)
}
