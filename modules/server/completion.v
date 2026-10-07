module server

import modules.lexer { Kind }
import modules.lsp { CompletionItem, CompletionList, PositionParams, TextEdit }
import modules.rpc { Fault, Payload, Request, Response }

pub fn (mut s Session) set_completion_limit(limit int) ! {
	if limit <= 0 { return error('completion limit must be positive') }
	s.completion_limit = limit
}

fn (mut s Session) completion(request Request) Response {
	fault := Fault{.invalid_params, 'expected completion parameters'}
	payload := request.params or { return Response.failure(request.id, fault) }
	params := payload.decode[lsp.CompletionParams]() or {
		return Response.failure(request.id, fault)
	}
	params.validate() or { return Response.failure(request.id, fault) }
	position := PositionParams{params.text_document, params.position}
	query := s.project_position(position) or {
		return Response.failure(request.id, err)
	}
	report := s.completion_report(query) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (mut s Session) completion_report(query ProjectPosition) !Payload {
	source := query.project.source(query.file) or {
		return Fault{.content_modified, 'missing completion source'}
	}
	parsed := s.documents.analyze(source.view)!
	found := query.project.completions(query.file, parsed.file, query.offset,
		s.completion_limit)!
	range := source.range(found.range, s.documents.encoding)!
	input := source.view.text.content
	escaped := found.range.start < input.len && input[found.range.start] == `@`
	mut items := []CompletionItem{cap: found.candidates.len()}
	for candidate in found.candidates.iter() {
		name := candidate.name
		keyword := Kind.word(name).is_keyword()
		spelling := if keyword || escaped { '@${name}' } else { name }
		label := if keyword { spelling } else { name }
		filter := if escaped { spelling } else { name }
		edit := TextEdit{range, label}
		items << CompletionItem{label, s.completion_kind, name, filter, edit}
	}
	return Payload.from(CompletionList{found.incomplete, items})
}
