module server

import modules.resolve { DefinitionLink }
import modules.text { Encoding }
import modules.lsp { Location, LocationLink, PositionParams }
import modules.rpc { Fault, Payload, Request, Response }

enum Navigation {
	definition
	type_definition
}

fn (mut s Session) navigation(request Request, kind Navigation) Response {
	fault := Fault{.invalid_params, 'expected navigation parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[PositionParams]() or {
		return Response.failure(request.id, fault)
	}
	query := s.project_position(params) or {
		return Response.failure(request.id, err)
	}
	resolved := match kind {
		.definition { query.project.definition(query.file, query.offset) }
		.type_definition {
			query.project.type_definition(query.file, query.offset)
		}
	}
	link := resolved or { return Response{request.id, Payload{}} }
	links := match kind {
		.definition { s.definition_links }
		.type_definition { s.type_definition_links }
	}
	report := query.report(link, links, s.documents.encoding) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (q ProjectPosition) report(link DefinitionLink, links bool,
	encoding Encoding) !Payload {
	source := q.project.source(q.file) or {
		return error('missing source document')
	}
	target := q.project.source(link.target.symbol.owner.file) or {
		return error('missing target document')
	}
	selection := target.range(link.target.selection, encoding)!
	if !links {
		return Payload.from([Location{target.view.uri, selection}])
	}
	origin := source.range(link.source, encoding)!
	range := target.range(link.target.range(), encoding)!
	location := LocationLink{origin, target.view.uri, range, selection}
	return Payload.from([location])
}
