module server

import modules.lsp { LabelOffsets, PositionParams }
import modules.rpc { Fault, Payload, Request, Response }

fn (mut s Session) signature_help(request Request) Response {
	fault := Fault{.invalid_params, 'expected signature help parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[PositionParams]() or {
		return Response.failure(request.id, fault)
	}
	query := s.project_position(params) or {
		return Response.failure(request.id, err)
	}
	report := s.signature_report(query) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (mut s Session) signature_report(query ProjectPosition) !Payload {
	source := query.project.source(query.file) or {
		return error('missing signature document')
	}
	caller := s.documents.analyze(source.view)!
	target := query.project.call(query.file, caller.file, query.offset) or {
		return Payload{}
	}
	declaration := s.documents.analyze(target.source.view)!
	signature := target.signature(declaration.file)!
	options := s.signature_options
	if options.offsets {
		return Payload.from(options.report[LabelOffsets](signature))
	}
	return Payload.from(options.report[string](signature))
}
