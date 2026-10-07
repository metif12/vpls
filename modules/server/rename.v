module server

import modules.analysis { RenameTarget }
import modules.lexer { Identifier }
import modules.lsp { PositionParams, TextEdit }
import modules.rpc { Fault, Payload, Request, Response }

fn (mut s Session) rename_target(params PositionParams) !RenameTarget {
	if !s.versioned_edits {
		return Fault{.request_failed, 'rename requires documentChanges support'}
	}
	query := s.project_position(params)!
	snapshot := query.project
	source := snapshot.source(query.file) or {
		return Fault{.content_modified, 'missing rename source'}
	}
	if source.view.version == none {
		return Fault{.request_failed, 'rename requires an open document'}
	}
	parsed := s.documents.analyze(source.view)!
	return snapshot.prepare_rename(query.file, query.offset, parsed.file) or {
		return Fault{.request_failed, err.msg()}
	}
}

fn (mut s Session) prepare_rename(request Request) Response {
	fault := Fault{.invalid_params, 'expected prepare rename parameters'}
	payload := request.params or { return Response.failure(request.id, fault) }
	params := payload.decode[PositionParams]() or {
		return Response.failure(request.id, fault)
	}
	target := s.rename_target(params) or {
		return Response.failure(request.id, err)
	}
	range := target.source.range(target.range, s.documents.encoding) or {
		return Response.failure(request.id, err)
	}
	text := target.source.view.text.content
	placeholder := text[target.range.start..target.range.end]
	report := lsp.PrepareRenameResult{range, placeholder}
	return Response.success(request.id, report)
}

fn (mut s Session) rename(request Request) Response {
	fault := Fault{.invalid_params, 'expected rename parameters'}
	payload := request.params or { return Response.failure(request.id, fault) }
	params := payload.decode[lsp.RenameParams]() or {
		return Response.failure(request.id, fault)
	}
	name := Identifier.new(params.new_name) or {
		return Response.failure(request.id, Fault{.invalid_params, err.msg()})
	}
	position := PositionParams{params.text_document, params.position}
	target := s.rename_target(position) or {
		return Response.failure(request.id, err)
	}
	report := s.rename_report(target, name) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (s &Session) rename_report(target RenameTarget, name Identifier) !Payload {
	ranges := target.edits(name) or {
		return Fault{.request_failed, err.msg()}
	}
	mut edits := []TextEdit{cap: ranges.len()}
	for span in ranges.iter() {
		range := target.source.range(span, s.documents.encoding)!
		edits << TextEdit{range, name.text}
	}
	view := target.source.view
	version := view.version or {
		return Fault{.content_modified, 'rename document is no longer open'}
	}
	document := lsp.EditDocument{view.uri, version}
	change := lsp.TextDocumentEdit{document, edits}
	return Payload.from(lsp.WorkspaceEdit{[change]})
}
