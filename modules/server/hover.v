module server

import modules.lsp { MarkupContent, PositionParams }
import modules.rpc { Fault, Payload, Request, Response }

fn (mut s Session) hover(request Request) Response {
	fault := Fault{.invalid_params, 'expected hover parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[PositionParams]() or {
		return Response.failure(request.id, fault)
	}
	query := s.project_position(params) or {
		return Response.failure(request.id, err)
	}
	report := s.hover_report(query) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (s &Session) hover_report(query ProjectPosition) !Payload {
	hover := query.project.hover(query.file, query.offset) or {
		return Payload{}
	}
	source := query.project.source(query.file) or {
		return error('missing hover document')
	}
	range := source.range(hover.range, s.documents.encoding)!
	contents := MarkupContent.new(s.hover_format, hover.signature(),
		hover.documentation())
	return Payload.from(lsp.Hover{contents, range})
}
