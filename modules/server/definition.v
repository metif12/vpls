module server

import modules.analysis { Project }
import modules.lsp { Location, LocationLink, PositionParams }
import modules.vfs { FileId }
import modules.rpc { Fault, Payload, Request, Response }

fn (mut s Session) definition(request Request) Response {
	fault := Fault{.invalid_params, 'expected definition parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[PositionParams]() or {
		return Response.failure(request.id, fault)
	}
	query := s.project_position(params) or {
		return Response.failure(request.id, err)
	}
	report := s.definition_report(query.project, query.file, query.offset) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (s &Session) definition_report(project &Project,
	file FileId, offset int) !Payload {
	link := project.definition(file, offset) or { return Payload{} }
	source := project.source(file) or {
		return error('missing source document')
	}
	target := project.source(link.target.symbol.owner.file) or {
		return error('missing target document')
	}
	encoding := s.documents.encoding
	selection := target.range(link.target.selection, encoding)!
	if !s.definition_links {
		return Payload.from([Location{target.view.uri, selection}])
	}
	origin := source.range(link.source, encoding)!
	range := target.range(link.target.range(), encoding)!
	location := LocationLink{origin, target.view.uri, range, selection}
	return Payload.from([location])
}
