module server

import modules.analysis { Project }
import modules.lsp { DefinitionParams, Location, LocationLink }
import modules.vfs { FileId }
import modules.rpc { Fault, Payload, Request, Response }

fn (mut s Session) definition(request Request) Response {
	fault := Fault{.invalid_params, 'expected definition parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[DefinitionParams]() or {
		return Response.failure(request.id, fault)
	}
	position := params.position.position() or {
		return Response.failure(request.id, Fault{.invalid_params, err.msg()})
	}
	view := s.document(params.text_document.uri) or {
		return Response.failure(request.id, err)
	}
	offset := view.text.offset(position, s.documents.encoding) or {
		return Response.failure(request.id, Fault{.invalid_params, err.msg()})
	}
	project := s.documents.type_project(view) or {
		return Response.failure(request.id, err)
	}
	report := s.definition_report(project, view.id, offset) or {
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
	target := project.source(link.target.owner.file) or {
		return error('missing target document')
	}
	encoding := s.documents.encoding
	selection := target.range(link.target.selection, encoding)!
	if !s.definition_links {
		return Payload.from([Location{target.document().uri, selection}])
	}
	origin := source.range(link.source.selection, encoding)!
	range := target.range(link.target.range(), encoding)!
	location := LocationLink{origin, target.document().uri, range, selection}
	return Payload.from([location])
}
